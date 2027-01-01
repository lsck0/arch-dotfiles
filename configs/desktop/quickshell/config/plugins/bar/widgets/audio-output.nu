#!/usr/bin/env -S setpriv --pdeathsig TERM nu --no-config-file
# Outputs no sink shows: a card plays one profile at a time, so a laptop's HDMI exists only once its speakers give way.

use std/assert

const PROFILE_PRO = "pro-audio"
const PORT_UNPLUGGED = "not available"
# S/PDIF reports no plug, it would be on offer on every usb headset
const PORT_TYPES_HIDDEN = [SPDIF]
const SINK_WAIT = 100ms
const SINK_TRIES_MAX = 30

def pactl-json [kind: string]: nothing -> list<record> {
    assert ($kind in [cards sinks]) $"pactl-json: ($kind) is not read here"
    # the availability is text, translated with the locale
    let listed = with-env {LC_ALL: C.UTF-8} { ^pactl --format=json list $kind } | from json
    assert ($listed | all { "name" in $in }) $"pactl-json: one of the ($kind) has no name"
    $listed
}

# Every plugged output of the cards in use that needs another profile; a card without a running output was turned off.
export def outputs-from [cards: list<record>]: nothing -> list<record> {
    $cards | each {|card|
        assert ("active_profile" in $card) $"outputs-from: ($card.name) names no active profile"
        let active = $card.profiles | get --optional $card.active_profile
        if ($active.sinks? | default 0) == 0 { return [] }

        let profiles = $card.profiles | transpose name profile | flatten profile
            | where available and sinks > 0 and name != $PROFILE_PRO
        $card.ports | values
            | where availability != $PORT_UNPLUGGED and type not-in $PORT_TYPES_HIDDEN and $card.active_profile not-in $it.profiles
            | each {|port|
                # the highest priority is stereo, with the microphone where the card has one
                let best = $profiles | where name in $port.profiles | sort-by priority | last 1 | get --optional 0
                if $best != null {
                    assert ($best.name != $card.active_profile) $"outputs-from: ($card.name) plays ($best.name) already"
                    let label = $port.properties | get --optional "device.product.name" | default $port.description
                    {card: $card.name, profile: $best.name, label: $label}
                }
            } | compact | uniq-by profile
    } | flatten
}

def sink-of [card: string]: nothing -> any {
    assert ($card != "") "sink-of: without a card every app's loopback matches"
    let sink = pactl-json sinks | where {|sink| ($sink.properties | get --optional "device.name") == $card } | get --optional 0.name
    assert ($sink != "") $"sink-of: a sink of ($card) without a name"
    $sink
}

def "main list" [] {
    let outputs = outputs-from (pactl-json cards)
    assert (($outputs | uniq-by card profile | length) == ($outputs | length)) $"list: an output twice in ($outputs | to nuon)"
    assert ($outputs | all { $in.label != "" }) $"list: a chip without a label: ($outputs | to nuon)"
    print ($outputs | to json --raw)
}

# wireplumber stores the profile: it comes back with the plug, and the card's best one plays while it is out.
def "main set" [card: string, profile: string] {
    if (outputs-from (pactl-json cards) | where card == $card and profile == $profile | is-empty) {
        error make --unspanned {msg: $"($card) offers no output ($profile)"}
    }

    assert ($profile not-in [off $PROFILE_PRO]) $"set: ($profile) is no output to pick"
    assert ($SINK_TRIES_MAX > 1) "set: the sink is looked for before it can be there"
    let before = sink-of $card
    ^pactl set-card-profile $card $profile

    for _ in 1..$SINK_TRIES_MAX {
        let sink = sink-of $card
        if $sink != null and $sink != $before {
            ^pactl set-default-sink $sink
            return
        }
        sleep $SINK_WAIT
    }

    error make --unspanned {msg: $"($card) switched to ($profile), no sink came up"}
}

def main [] {
    print --stderr (help main)
    exit 2
}
