#!/usr/bin/env -S nu --no-config-file
# direct, proton, tor or offline; wg0 and the SOCKS pool are not routes. Offline also cycles wg0.
use std/assert
use lib.nu [
    notify notify-failed cycle-next status-record status-print toggle-run state-get state-set state-file
    root-run unit-active exclusive-run state-check failure-raise HOMELAB_LINK PROTON_LINK proton-up proton-down
    homelab-down tunnel-want-set tunnel-want-check
]
use ../lib/state.nu [xdg file-lines flag]

const ROUTES = {direct: Direct, proton: ProtonVPN, tor: Tor, offline: Offline}
const COUNTRY = "CH"
const TOR_UNIT = "tor-router.service"
const NM_ONLINE_TIMEOUT_S = 30
# the persona dispatcher's mark on a tor it started (lockdown-tor on a foreign network); vpn-up stops that one itself
const DISPATCHER_TOR = "/run/persona-tor"
# its note of my tor route, stopped while a captive portal window is open and started again at its end
const PORTAL_TOR = "/run/persona-portal-tor"
const PORTMASTER_UNIT = "portmaster.service"
# all toggle-root's guard-stop takes
const GUARDS = [$TOR_UNIT $PORTMASTER_UNIT]
# protonvpn refreshes a stale server list and still fails that connect; the next one has the list
const SERVERS_STALE = "Server list is outdated"
const RFKILL_FIELDS = "TYPE,SOFT"
const RFKILL_ROW = "{type} {soft}"
# what offline cut, for the way back
const RECORD_RADIOS = "offline-rfkill"
const RECORD_VPN = "offline-vpn"
# with the persona dispatcher as a pre-up hook, root stops portmaster before proton0 activates and nothing asks here
const DISPATCHER_PRE_UP = "/etc/NetworkManager/dispatcher.d/pre-up.d/90-anonymous-persona"

def radios []: nothing -> table {
    let columns = $RFKILL_FIELDS | split row "," | each { $"{($in | str lowercase)}" } | str join " "
    assert ($RFKILL_ROW == $columns) $"radios: rfkill prints ($columns), read as ($RFKILL_ROW)"
    ^rfkill -rno $RFKILL_FIELDS | lines | parse $RFKILL_ROW
}

# networking off alone: a radio unblocked meanwhile (bluetooth for headphones) leaves the machine offline
def offline []: nothing -> bool { (^nmcli networking | complete).stdout == "disabled\n" }

def current []: nothing -> string {
    let route = if (offline) { "offline" } else if (proton-up) { "proton" } else if (unit-active $TOR_UNIT) { "tor" } else { "direct" }
    assert ($route in $ROUTES) $"current: ($route) is none of ($ROUTES | columns | str join ', ')"
    $route
}

# Stopping a guard lowers, so it is one helper call for all of them: one prompt at most (49-toggles.rules).
def guards-stop [...units: string]: nothing -> nothing {
    assert ($units | is-not-empty) "guards-stop: no guard named"
    assert ($units | all { $in | str ends-with ".service" }) $"guards-stop: a unit without its type in ($units | str join ', ')"
    assert (($GUARDS | uniq | length) == ($GUARDS | length)) $"guards-stop: a guard twice in ($GUARDS | str join ', ')"
    assert ($units | all { $in in $GUARDS }) $"guards-stop: toggle-root refuses all of ($units | str join ', ') for one it does not know"
    let active = $units | where { unit-active $in }
    if ($active | is-not-empty) { root-run guard-stop ...$active }
}

# The persona dispatcher's own portmaster decision, through the helper; proton0 going down gets it from the dispatcher.
def portmaster-restore []: nothing -> nothing {
    try { root-run portmaster-restore } catch {|err| print --stderr $"portmaster left as it is: ($err.msg)" }
}

def proton-connect []: nothing -> nothing {
    assert ($COUNTRY =~ '^[A-Z]{2}$') $"proton-connect: ($COUNTRY) is no country code"
    assert ($DISPATCHER_PRE_UP | str starts-with "/etc/NetworkManager/") $"proton-connect: NetworkManager never runs ($DISPATCHER_PRE_UP)"
    assert ($PORTMASTER_UNIT in $GUARDS) $"proton-connect: toggle-root never stops ($PORTMASTER_UNIT)"
    assert ($DISPATCHER_PRE_UP | str contains "/pre-up.d/") $"proton-connect: ($DISPATCHER_PRE_UP) runs after proton0 is up, too late for portmaster"
    let settings = xdg config Proton VPN settings.json

    # the app writes every default into settings.json, killswitch 0 included: the value counts, not the key
    if (try { (open $settings).killswitch? | default 0 } catch { 0 }) == 0 {
        # without it a dropped tunnel falls back to the bare link: no connect then
        try { ^protonvpn config set kill-switch standard | complete | failure-raise protonvpn } catch {|err|
            error make {msg: $"kill switch not set: ($err.msg)"}
        }
    }

    if not ($DISPATCHER_PRE_UP | path exists) { guards-stop $PORTMASTER_UNIT }

    let dial = {|| ^protonvpn connect --country $COUNTRY | complete | $in.stdout + $in.stderr }
    let first = do $dial
    let output = if not (proton-up) and ($first | str contains $SERVERS_STALE) { do $dial } else { $first }

    # toggle-vpn finds no proton0 to take down while this dials
    tunnel-want-check proton { proton-down; portmaster-restore }

    if $output =~ '(?i)authentication required' {
        notify ProtonVPN "Not signed in, run 'protonvpn signin' in a terminal first" --critical
    }

    if not (proton-up) {
        portmaster-restore
        error make {msg: $"connect failed: ($output)"}
    }
}

def proton-disconnect []: nothing -> nothing {
    if not (proton-up) { return }
    proton-down
    portmaster-restore
}

def tor-stop []: nothing -> nothing {
    assert ($TOR_UNIT != $PORTMASTER_UNIT) "tor-stop: it would stop portmaster"
    # stopped for a portal window it is inactive, and would still come back at the window's end
    if ($PORTAL_TOR | path exists) { root-run guard-stop $TOR_UNIT } else { guards-stop $TOR_UNIT }
}

# radio types and wg0, persistent: NM's networking off and the rfkill blocks outlast a reboot, rfkill ids may not
def offline-enter []: nothing -> nothing {
    assert ($RECORD_RADIOS != $RECORD_VPN) "offline: the vpn's record would overwrite the radios'"
    assert ($ROUTES.offline? != null) "offline: the route has no name for its toast"
    let vpn = (try { toggle-run vpn get | str trim }) == on

    # quiet: the route's own toast says offline; a failure still toasts
    if $vpn {
        try { with-env {TOGGLES_QUIET: "1"} { toggle-run vpn off } } catch { print --stderr "offline: failed to take wg0 down, continuing" }
    }

    proton-disconnect

    # offline cuts every link below tor anyway: a declined password prompt must not leave the switch half done
    try { tor-stop } catch { print --stderr "offline: tor keeps running, its links go down anyway" }

    radios | where soft == unblocked | get type | uniq | str join "\n" | save --force (state-file $RECORD_RADIOS)
    state-set $RECORD_VPN (if $vpn { "on" } else { "off" })
    ^nmcli networking off | complete | failure-raise nmcli
    ^rfkill block all | complete | failure-raise rfkill
    assert (state-file $RECORD_RADIOS | path exists) "offline: the way back does not know what was cut"
    assert ((state-get $RECORD_VPN) == (if $vpn { "on" } else { "off" })) "offline: the way back forgets the vpn"
}

# --homelab-off: the way back leads to proton, which the homelab vpn must not come up beside.
def offline-leave [--homelab-off]: nothing -> nothing {
    let saved = state-file $RECORD_RADIOS
    let radios_cut = file-lines $saved
    let vpn = state-get $RECORD_VPN
    assert ($radios_cut | all { $in !~ '\s' }) $"offline-leave: a radio type is one word: ($radios_cut | str join ', ')"
    assert (($radios_cut | uniq | length) == ($radios_cut | length)) $"offline-leave: a radio cut twice: ($radios_cut | str join ', ')"
    assert ($vpn in [on off]) $"offline-leave: the vpn was ($vpn) before"

    # no record: leave every radio as it is, rather than lifting a block set outside this switch
    for type in $radios_cut { ^rfkill unblock $type | complete | failure-raise rfkill }

    ^nmcli networking on | complete | failure-raise nmcli
    let vpn_back = {|| try { with-env {TOGGLES_QUIET: "1"} { toggle-run vpn on o> /dev/null }; true } catch { false } }

    if $vpn == on and not $homelab_off and not (do $vpn_back) {
        notify Route "Back online, but the homelab vpn did not come back" --critical
    }

    rm --force $saved (state-file $RECORD_VPN)
    assert (not ($saved | path exists)) "offline-leave: a kept record reads as a machine still cut off"
    assert ((state-get $RECORD_VPN) == off) "offline-leave: the next way back would raise the vpn again"
}

# quiet: the route's own toast speaks for the switch
def homelab-switch [state: string]: nothing -> nothing {
    assert ($state in [on off]) $"homelab-switch: the vpn is on or off, not ($state)"
    assert ($HOMELAB_LINK != $PROTON_LINK) "homelab-switch: proton's own link would be taken down"
    with-env {TOGGLES_QUIET: "1"} { toggle-run vpn $state } | ignore
    # a flip of its own still under way turns this one away without a failure
    if $state == off { homelab-down }
}

# only a user-chosen tor stops, after proton0 is up; the dispatcher stops its own
def "main _apply" [route: string, --keep-tor]: nothing -> nothing {
    assert ($route in $ROUTES) $"route: ($route) is none of ($ROUTES | columns | str join ', ')"
    assert ($env.TOGGLE_LOCK_HELD? != null) "route: two applies at once could leave the bare link open"
    assert ($NM_ONLINE_TIMEOUT_S > 0) "route: proton would dial before the link is back"
    assert ($DISPATCHER_TOR | str starts-with "/run/") $"route: ($DISPATCHER_TOR) would mark a tor of the last boot"
    let from = current

    # a record outlives networking turned on outside this switch: its radios are still blocked
    let blocked = $from == offline or (state-file $RECORD_RADIOS | path exists)

    # also with proton up already: a homelab still on its way up then gives way
    if $route == proton { tunnel-want-set proton }
    let tor_paused = $route == direct and ($PORTAL_TOR | path exists)
    # still a reply: the bar marks the route busy until the script reports back
    if $route == $from and not $tor_paused and not ($blocked and $route != offline) {
        notify Route ($ROUTES | get $route)
        return
    }

    # one tunnel at a time: proton's kill switch cuts wg0. Down first, the dispatcher covers a foreign link with tor
    let homelab_up = $route == proton and ($HOMELAB_LINK | path exists)
    let homelab = $homelab_up or ($route == proton and $blocked and (state-get $RECORD_VPN) == on)

    try {
        if $blocked { offline-leave --homelab-off=($route == proton) }
        if $homelab_up { homelab-switch off }
        let dispatcher_tor = $DISPATCHER_TOR | path exists
        match $route {
            direct => { proton-disconnect; tor-stop }
            proton => {
                if $from == offline { ^nm-online -qt $NM_ONLINE_TIMEOUT_S | complete | ignore }
                proton-connect
                if not $keep_tor and not $dispatcher_tor {
                    try { tor-stop } catch { notify Route "ProtonVPN is up, tor keeps running beside it" }
                }
            }
            tor => { root-run tor-start; proton-disconnect }
            offline => { offline-enter }
            _ => { error make {msg: $"no way to ($route)"} }
        }
    } catch {|err|
        let cause = $err.msg | str trim | lines | first
        # a failed proton leaves the machine as it was, the homelab included; still offline, its record brings it back
        if $homelab and not ((proton-up) or (offline) or ($HOMELAB_LINK | path exists)) {
            try { homelab-switch on } catch { print --stderr "route: the homelab vpn did not come back" }
        }
        notify-failed Route $cause --to ($ROUTES | get $route) --now ($ROUTES | get (current))
        print --stderr $err.msg
        exit 1
    }

    notify Route ($ROUTES | get (current))
}

# without NetworkManager (WSL) every route is a press that fails: hidden
def "main get" [--json] {
    let available = which nmcli | is-not-empty
    let route = if $available { current } else { "direct" }
    let labels = $ROUTES | values
    assert (($ROUTES | columns | first) == direct) "get: the bar shows the first route as off, that is the bare link"
    assert ($labels | all { $in != "" }) "get: a route without a label"
    assert (($labels | uniq | length) == ($labels | length)) $"get: two routes read the same: ($labels | str join ', ')"

    status-print (status-record Route $route --text ($ROUTES | get $route) --states ($ROUTES | columns) --available=$available) $json
}

def "main set" [route: string, --keep-tor] {
    state-check route $route ($ROUTES | columns)
    let kept = flag keep-tor $keep_tor
    assert ($kept in [[] ["--keep-tor"]]) $"set: _apply knows no ($kept | str join ' ')"
    exclusive-run Route _apply $route ...$kept
}

def "main direct" [] {
    assert ("direct" in $ROUTES) "main direct: the route is gone, its verb is not"
    main set direct
}

def "main proton" [--keep-tor] {
    assert ("proton" in $ROUTES) "main proton: the route is gone, its verb is not"
    main set proton --keep-tor=$keep_tor
}

def "main tor" [] {
    assert ("tor" in $ROUTES) "main tor: the route is gone, its verb is not"
    main set tor
}

def "main offline" [] {
    assert ("offline" in $ROUTES) "main offline: the route is gone, its verb is not"
    main set offline
}

# offline is no stop of the cycle: a press too many must not cut the machine off
def "main toggle" [] {
    let from = current
    let routes = $ROUTES | columns | where $it != offline
    assert (($routes | length) >= 2) "toggle: a press has nowhere to go"
    let next = $routes | cycle-next $from
    assert ($from != offline or $next == direct) $"toggle: the way back from offline leads to ($next)"
    assert ($next != offline) $"toggle: a press on ($from) cuts the machine off"
    assert ($next in $ROUTES) $"toggle: ($next) is no route"
    main set $next
}

# Route: get [--json], set <route> or direct|proton|tor|offline, toggle (next of direct, proton, tor; bare call).
def main [] { main toggle }
