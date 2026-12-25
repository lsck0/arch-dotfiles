#!/usr/bin/env -S nu --no-config-file
# The persona dispatcher's captive portal window on the untrusted links: on opens it, off ends it early.
use std/assert
use lib.nu [switch-run root-run trusted-links]

const DISPATCHER = "/etc/NetworkManager/dispatcher.d/90-anonymous-persona"
const PORTAL_TIMERS = "persona-portal-*.timer"
const FIELDS = "DEVICE,STATE"
# anchored: "connected (externally)" is a link nmcli does not run
const ROW = '^(?<dev>[^:]*):(?<state>.*)$'

# The connected physical links the dispatcher treats as foreign; toggle-root decides the same on its own.
def foreign-links []: nothing -> list<string> {
    assert ($ROW | str ends-with "$") $"foreign-links: ($ROW) cuts the state short"
    assert (($ROW | parse --regex '<(?<name>\w+)>' | get name) == [dev state]) $"foreign-links: ($ROW) does not read ($FIELDS)"
    let trusted = trusted-links
    ^nmcli -t -f $FIELDS device | lines | parse --regex $ROW
    | where {|l| $l.state == connected and $l.dev not-in $trusted }
    | where {|l| $"/sys/class/net/($l.dev)/device" | path exists }
    | get dev
}

def portal-open []: nothing -> bool {
    assert ($PORTAL_TIMERS | str ends-with ".timer") $"portal-open: no timer matches ($PORTAL_TIMERS)"
    assert ("*" in $PORTAL_TIMERS) $"portal-open: ($PORTAL_TIMERS) names no link, each has a timer of its own"
    ^systemctl list-units --type timer --state active --plain --no-legend $PORTAL_TIMERS | str trim | is-not-empty
}

# Captive portal: get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    assert ($DISPATCHER | str starts-with "/etc/NetworkManager/dispatcher.d/") $"portal: NetworkManager never runs ($DISPATCHER)"
    assert ($PORTAL_TIMERS | str starts-with "persona-portal-") $"portal: toggle-root opens no ($PORTAL_TIMERS)"

    switch-run {
        label: "Captive portal"
        available: {|| ($DISPATCHER | path exists) and ((portal-open) or (foreign-links | is-not-empty)) }
        is-on: {|| portal-open }
        on: {|| root-run portal on }
        off: {|| root-run portal off }
    } $action --json=$json
}
