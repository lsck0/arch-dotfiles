#!/usr/bin/env -S nu --no-config-file
# Trusts the default route's gateway mac (no lockdown, no homelab wiring); a secret: a mac is all a rogue AP needs.

use std/assert
use lib.nu [DOT switch-run trusted-links option-value failure-raise]
use ../lib/secrets.nu [secret-is-plaintext OWNER_WITNESS]
use ../lib/profile.nu [profile-has]
use ../lib/state.nu [EXIT_PENDING file-lines save-atomic]
# the links 70-home-network decided home; trusted too, but by home_gateways, which this switch does not change
use ../lib/network.nu [HOME_NETWORK TRUSTED_NETWORK]

const WITNESS = path self ../.. | path join $OWNER_WITNESS
const SECRET = path self ../../configs/secrets/keys/trusted-gateways
const MODULE = "base/networkmanager"
const KEY = "trusted_gateways"
const OPTION = $"($MODULE).($KEY)"
const MAC = '^([0-9a-f]{2}:){5}[0-9a-f]{2}$'
const SECRET_MODE = "600"

# The physical link of the default route and its gateway's mac, null without one.
def uplink []: nothing -> any {
    let route = ^ip -j -4 route show default | from json
        | where {|r| $r.gateway? != null and ($"/sys/class/net/($r.dev)/device" | path exists) }
        | sort-by {|r| $r.metric? | default 0 } | get --optional 0

    if $route == null { return null }
    let mac = ^ip -j neigh show $route.gateway dev $route.dev | from json | get --optional 0.lladdr
    if $mac == null { return null }

    {dev: $route.dev, mac: ($mac | str lowercase)}
}

def secrets-unlocked []: nothing -> bool {
    assert ($WITNESS | str contains "/configs/secrets/") $"secrets-unlocked: ($WITNESS) is readable on every checkout"
    assert ($WITNESS != $SECRET) "secrets-unlocked: a list not written yet would read as locked"
    secret-is-plaintext $WITNESS
}

def option-listed []: nothing -> list<string> { option-value $MODULE $KEY | str lowercase }

# Locked, the file is git-crypt's blob: nothing readable.
def secret-listed []: nothing -> list<string> {
    assert ($SECRET | str contains "/configs/secrets/keys/") $"secret-listed: git-crypt does not lock ($SECRET)"
    if not (secret-is-plaintext $SECRET) { return [] }
    open --raw $SECRET | lines | str lowercase | where $it =~ $MAC
}

# option: option-listed, read once per flip (each read is a whole dot set)
def listed [option: list<string>]: nothing -> list<string> {
    let secret = secret-listed
    let gateways = $secret ++ $option | uniq
    assert ($secret | all { $in in $gateways }) "listed: a secret gateway would be dropped by the next store"
    assert ($option | all { $in in $gateways }) "listed: a gateway of the option would be dropped by the next store"
    $gateways
}

# A pending system part is no failure: the network follows on the next system apply, as the toast ({said}) says.
def settled [run: record]: nothing -> any {
    assert ($EXIT_PENDING != 0) "settled: every run would read as pending"
    assert ("exit_code" in $run) "settled: dot was not run through complete"
    if $run.exit_code == $EXIT_PENDING {
        {said: "Saved; the network changes with the next dot apply --system"}
    } else {
        $run | failure-raise dot
    }
}

# Unlocked, the secret takes the whole list and the option is emptied of what it held; locked, the option does.
def store [gateways: list<string>, option: list<string>]: nothing -> any {
    # a gateway that is no mac would be stored and never read back
    if not ($gateways | all { $in =~ $MAC }) { error make {msg: $"no mac among the gateways: ($gateways | str join ', ')"} }
    assert (($gateways | uniq | length) == ($gateways | length)) "store: a gateway twice, taking it back would leave one"
    assert ($OPTION =~ '^[^/]+/[^/.]+\.[^.]+$') $"store: dot set takes no ($OPTION)"
    if not (secrets-unlocked) {
        return (settled (^nu --no-config-file $DOT set --machine $OPTION ($gateways | to nuon) | complete))
    }

    # emptied, never deleted (root keeps a secret it is not sent); renamed in, so a concurrent apply never packs half
    $gateways | each { $"($in)\n" } | str join | save-atomic $SECRET --mode $SECRET_MODE
    assert ((secret-listed) == $gateways) "store: the secret does not hold the list, the option keeps its copy"

    if ($option | is-not-empty) {
        settled (^nu --no-config-file $DOT set --machine $OPTION "[]" | complete)
    } else {
        settled (^nu --no-config-file $DOT apply --system | complete)
    }
}

def link []: nothing -> record {
    let link = uplink
    if $link == null { error make {msg: "no wired or wifi link with a gateway"} }
    if $link.dev in (file-lines $HOME_NETWORK) { error make {msg: $"($link.dev) is home, set by home_gateways"} }
    $link
}

# Trusted network: get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    assert ($HOME_NETWORK != $TRUSTED_NETWORK) $"trust: every trusted link in ($HOME_NETWORK) would read as home"
    assert ($HOME_NETWORK | str starts-with "/run/") $"trust: ($HOME_NETWORK) would name last boot's links"

    switch-run {
        label: "Trusted network"
        # home is not this switch's to take back: hidden there, not on with an off that fails
        available: {|| let link = uplink; $link != null and $link.dev not-in (file-lines $HOME_NETWORK) }
        is-on: {|| let link = uplink; $link != null and $link.dev in (trusted-links) }
        on: {||
            # a rejoined wifi has a random mac: storing a listed one again reruns the home step
            let link = link
            # the option is the public repo's platform file, which the next dot sync pushes
            if not (secrets-unlocked) and (profile-has secrets) {
                error make {msg: "configs/secrets is locked: unlock it to trust this network"}
            }
            let option = option-listed
            let gateways = listed $option | append $link.mac | uniq
            store $gateways $option | default {said: $"Trusted ($link.dev), gateway ($link.mac)"}
        }
        off: {||
            let option = option-listed
            let gateways = listed $option
            let mac = (link).mac
            if $mac not-in $gateways {
                error make {msg: (if (secrets-unlocked) {
                    $"gateway ($mac) is not on the trusted list"
                } else {
                    "configs/secrets is locked: unlock it to change the trusted list"
                })}
            }
            let kept = $gateways | where $it != $mac
            assert (($kept | length) == ($gateways | length) - 1) $"trust: forgetting ($mac) drops ($gateways | length) to ($kept | length)"
            store $kept $option
        }
    } $action --json=$json
}
