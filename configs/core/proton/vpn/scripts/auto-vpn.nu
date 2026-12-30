#!/usr/bin/env -S nu --no-config-file
# no connectivity check before a connect: until proton0 is up the system layer keeps the link on tor

const REPO = path self | path expand | path dirname --num-levels 6
const TOGGLE = $REPO | path join scripts toggles toggle-route.nu
# trusted, not only home: a trusted network needs no vpn either
use ($REPO | path join scripts toggles lib.nu) [trusted-links]
use ($REPO | path join scripts lib network.nu) [WG_IFACE]
use std/assert
const LAST_TRUSTED = "trusted"
const LINK_TYPES = [ethernet wifi gsm bt]
const MOBILE_TYPES = [gsm bt]
# 70-home-network decides a new link in parallel with nmcli monitor (up to 2 s of arping)
const TRUST_WAIT = 3sec
const RETRY_FIRST = 15sec
const RETRY_MAX = 5min
const RETRY_ATTEMPTS = 6
const MONITOR_END = "eof"
# nmcli monitor's line once a captive portal is passed: a network given up on behind its portal gets its tries back
const CONNECTIVITY_FULL = "Connectivity is now 'full'"
# the persona dispatcher's mark on a tor it started; a tor route without it is the user's choice
const DISPATCHER_TOR = "/run/persona-tor"
# a tor route the user picked, stopped while a captive portal window is open: still that choice
const PORTAL_TOR = "/run/persona-portal-tor"

def route []: nothing -> string { do { ^$TOGGLE get } | complete | get stdout | str trim }

def vpn-on [route: string]: nothing -> bool { $route == "proton" }

# a tor route the user picked stays: auto-vpn neither adds proton beside it nor ends it on a trusted network
def user-tor [route: string]: nothing -> bool {
    ($route == "tor" and not ($DISPATCHER_TOR | path exists)) or ($PORTAL_TOR | path exists)
}

# the homelab's tunnel carrying the default route, not only the lab's subnets
def tunnel-full []: nothing -> bool {
    assert ($WG_IFACE != "") "tunnel-full: no tunnel named, the bare link's default would count as one"
    assert ($WG_IFACE !~ '^proton') $"tunnel-full: ($WG_IFACE) is proton's own link, it would never be dialed"
    do { ^ip -4 route show table all default dev $WG_IFACE } | complete | get stdout | str trim | is-not-empty
}

def decide [state: record]: nothing -> record {
    assert ($state.attempts <= $RETRY_ATTEMPTS) $"auto-vpn: ($state.attempts) attempts on ($state.last)"
    # DEVICE last: a bluetooth one is an address, its escaped colons stay in the remainder
    let links = do { ^nmcli -t -f TYPE,STATE,CON-PATH,DEVICE device } | complete | get stdout | lines
        | parse --regex '^(?<type>[^:]*):(?<state>[^:]*):(?<path>[^:]*):(?<dev>.*)$'
        | where type in $LINK_TYPES and state == connected

    if ($links | is-empty) { return ($state | update retry_at null) }
    let route = route
    if (user-tor $route) { return ($state | update retry_at null) }
    let trusted_links = trusted-links

    if ($links | all { $in.type not-in $MOBILE_TYPES and $in.dev in $trusted_links }) {
        if $state.last != $LAST_TRUSTED and (vpn-on $route) and not (try { ^$TOGGLE direct; true } catch { false }) {
            print --stderr "auto-vpn: switching to direct on a trusted network failed, retrying"
            return ($state | merge {retry_at: ((date now) + $RETRY_FIRST)})
        }
        return ($state | merge {last: $LAST_TRUSTED, retry_at: null})
    }

    # proton's kill switch would cut the tunnel on every try; its tries start over once the tunnel is gone
    if (tunnel-full) { return ($state | merge {attempts: 0, retry_at: null}) }

    let net = $links.path | str join " "
    # NetworkManager's paths start with a slash, so no network is ever taken for the trusted mark
    assert ($net != $LAST_TRUSTED) "auto-vpn: this network would count as trusted"
    let state = if $state.last != $net { {last: $net, attempts: 0, retry_at: ((date now) + $TRUST_WAIT)} } else { $state }
    assert ($state.last == $net) "auto-vpn: the attempts of another network would count"
    let due = $state.retry_at == null or (date now) >= $state.retry_at

    # a time left by a trusted network's failed switch would wake this every second
    if $state.attempts >= $RETRY_ATTEMPTS { return ($state | update retry_at null) }
    if not $due { return $state }

    let attempts = $state.attempts + 1
    # tor covers the link meanwhile and the next try is due by itself: only the last failure is worth a toast
    let silent = if $attempts < $RETRY_ATTEMPTS { {TOGGLES_SILENT: "1"} } else { {} }
    if (vpn-on $route) or (try { with-env $silent { ^$TOGGLE proton --keep-tor }; true } catch { false }) {
        return ($state | merge {attempts: $RETRY_ATTEMPTS, retry_at: null})
    }

    let delay = [($RETRY_FIRST * (2 ** ($attempts - 1))) $RETRY_MAX] | math min
    assert ($delay >= $RETRY_FIRST) $"auto-vpn: a wait of ($delay) before the next try"

    $state | merge {attempts: $attempts, retry_at: (if $attempts < $RETRY_ATTEMPTS { (date now) + $delay })}
}

# nmcli's end ends this, the unit restarts it
def main []: nothing -> nothing {
    assert ($MOBILE_TYPES | all { $in in $LINK_TYPES }) "auto-vpn: a mobile link nmcli is not asked for"
    assert ($MONITOR_END != $CONNECTIVITY_FULL) "auto-vpn: the monitor's end would count as a passed portal"
    assert ($RETRY_FIRST < $RETRY_MAX) "auto-vpn: the wait never grows"
    # 70-home-network's arping
    assert ($TRUST_WAIT > 2sec) "auto-vpn: a connect before the link's trust is known"
    job spawn {
        # CONNECTIVITY_FULL is matched in nmcli's untranslated wording
        for line in (with-env {LC_ALL: C} { ^nmcli monitor err> /dev/null } | lines) { $line | job send 0 }
        $MONITOR_END | job send 0
    } | ignore

    # a start is no move onto a trusted network: a proton route already up there is the user's
    mut state = decide {last: $LAST_TRUSTED, attempts: 0, retry_at: null}

    loop {
        let message = if $state.retry_at == null { job recv } else {
            let wait = [($state.retry_at - (date now)) 1sec] | math max
            assert ($wait > 0sec) "auto-vpn: job recv would return at once, again and again"
            try { job recv --timeout $wait } catch { null }
        }

        if $message == $MONITOR_END { return }
        if $message == $CONNECTIVITY_FULL { $state = $state | merge {attempts: 0, retry_at: (date now)} }
        $state = decide $state
        let wait_max = (date now) + $RETRY_MAX
        assert ($state.retry_at == null or $state.retry_at <= $wait_max) $"auto-vpn: nothing is tried before ($state.retry_at)"
    }
}
