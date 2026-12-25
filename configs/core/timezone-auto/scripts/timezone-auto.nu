#!/usr/bin/env -S nu --no-config-file

const REPO = path self ../../../..
const TOGGLES = $REPO | path join scripts toggles
use ($REPO | path join scripts lib proc.nu) [notify]
use ($REPO | path join scripts lib state.nu) [ADMIN_GROUP admin file-lines xdg]
use ($REPO | path join scripts lib network.nu) [TRUSTED_NETWORK]
use ($REPO | path join scripts toggles lib.nu) [shell-call]
# not ipapi.co: it 429ed about every second keyless request
const LOOKUP_URL = "https://ipinfo.io/json"
const LOOKUP_TIMEOUT = 8sec
const RETRY_DELAY = 5sec
# core/timezone-auto's any_network option
const ANY_NETWORK = "/etc/NetworkManager/timezone-auto-any-network"
const ZONEINFO = "/usr/share/zoneinfo"
const TZ_SHAPE = '^[A-Za-z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+){1,2}$'

def disabled-flag []: nothing -> path {
    xdg state toggles timezone-auto-disabled
}

def tz-current []: nothing -> string {
    do { ^timedatectl show -p Timezone --value } | complete | get stdout | str trim
}

# The tunnel carrying traffic, null for none; an unknown state counts as up, so nothing geolocates through an exit.
def tunnel-up []: nothing -> any {
    let get = {|name| do { ^($TOGGLES | path join $"toggle-($name).nu") get } | complete | get stdout | str trim }
    let route = do $get route

    if $route not-in [direct offline] { return (if $route == "" { "route?" } else { $route }) }
    if (do $get vpn) != off { return vpn }
    null
}

# Without base/networkmanager's home dispatcher no link is ever trusted: only any_network lets the lookup run there.
def off-trusted []: nothing -> bool {
    not ($ANY_NETWORK | path exists) and (file-lines $TRUSTED_NETWORK | is-empty)
}

def tz-valid [tz: string]: nothing -> bool {
    ($tz =~ $TZ_SHAPE) and (($ZONEINFO | path join $tz | path expand | path type) == file)
}

def lookup []: nothing -> any {
    try { http get --full --allow-errors --max-time $LOOKUP_TIMEOUT $LOOKUP_URL } catch { null }
}

def tz-detect []: nothing -> any {
    let first = lookup

    let response = if $first != null and ($first.status == 429 or $first.status >= 500) {
        sleep $RETRY_DELAY
        lookup
    } else { $first }

    if $response == null { return null }
    let tz = if ($response.body | describe) =~ '^record' { $response.body.timezone? | default "" } else { "" }
    if $tz == "" { error make {msg: $"timezone-auto: ipinfo.io answered HTTP ($response.status) without a timezone"} }

    $tz
}

# Why detection is skipped, null when it may run: nothing reaches ipinfo.io unless the answer could be used.
def suppressed []: nothing -> any {
    if (disabled-flag | path exists) { return "disabled" }
    if (off-trusted) { return "off a trusted network" }
    let tunnel = tunnel-up
    if $tunnel != null { return $"tunnel ($tunnel)" }
    if not (admin) { return $"not in ($ADMIN_GROUP)" }
    null
}

def apply []: nothing -> nothing {
    if (suppressed) != null { return }
    let current = tz-current
    let want = tz-detect

    if $want == null or $want == $current { return }
    if not (tz-valid $want) { error make {msg: $"timezone-auto: ipinfo.io named an unknown timezone '($want)'"} }
    ^timedatectl --no-ask-password set-timezone $want
    notify timezone "Timezone updated" $"($current) -> ($want)" | ignore
    shell-refresh
}

# The running shell re-reads the zone through its IPC; a stopped shell (a session without the desktop group, or none
# yet) reads it at its start, so only a running one that refuses the call is a failure.
def shell-refresh []: nothing -> nothing {
    if (do { ^systemctl --user is-active --quiet quickshell.service } | complete).exit_code != 0 { return }
    let call = shell-call shell reloadTimezone | complete
    if $call.exit_code == 0 { return }
    print -e $"timezone-auto: the shell kept its old zone, IPC failed: ($call.stderr | str trim)"
    exit 1
}

def main []: nothing -> nothing { apply }

def "main apply" []: nothing -> nothing { apply }

def "main status" []: nothing -> nothing {
    let reason = suppressed

    let detected = if $reason != null { $"\(($reason), no lookup\)" } else {
        try { tz-detect | default "(unavailable)" } catch { "(unavailable)" }
    }

    print $"current:  (tz-current)"
    print $"auto:     (if (disabled-flag | path exists) { 'disabled' } else { 'enabled' })"
    print $"detected: ($detected)"
}

def "main enable" []: nothing -> nothing {
    rm --force (disabled-flag)
    print "timezone auto-detection enabled"
}

def "main disable" []: nothing -> nothing {
    mkdir (disabled-flag | path dirname)
    touch (disabled-flag)
    print "timezone auto-detection disabled"
}
