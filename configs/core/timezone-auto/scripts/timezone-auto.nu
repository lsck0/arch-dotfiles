#!/usr/bin/env -S nu --no-config-file

const REPO = path self ../../../..
const TOGGLES = $REPO | path join scripts toggles
use ($REPO | path join scripts lib proc.nu) [notify]
use ($REPO | path join scripts lib state.nu) [ADMIN_GROUP admin file-lines xdg]
use ($REPO | path join scripts lib network.nu) [TRUSTED_NETWORK]
use ($REPO | path join scripts toggles lib.nu) [shell-call]
use std/assert
# not ipapi.co: it 429ed about every second keyless request
const LOOKUP_URL = "https://ipinfo.io/json"
const LOOKUP_TIMEOUT = 8sec
const RETRY_DELAY = 5sec
# core/timezone-auto's any_network option
const ANY_NETWORK = "/etc/NetworkManager/timezone-auto-any-network"
const RULES = $REPO | path join configs core timezone-auto config 49-timezone-auto.rules
const ZONEINFO = "/usr/share/zoneinfo"
const LOCALTIME = "/etc/localtime"
const TZ_SHAPE = '^[A-Za-z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+){1,2}$'

def disabled-flag []: nothing -> path {
    let flag = xdg state toggles timezone-auto-disabled
    assert not ($flag | str starts-with (xdg runtime)) "timezone-auto: the choice to disable it ends with the session"
    assert not ($flag | str starts-with (xdg cache)) "timezone-auto: a cleared cache enables it again"
    $flag
}

def tz-current []: nothing -> string {
    do { ^timedatectl show -p Timezone --value } | complete | get stdout | str trim
}

# The tunnel carrying traffic, null for none; an unknown state counts as up, so nothing geolocates through an exit.
def tunnel-up []: nothing -> any {
    # a missing toggle would read as an unknown route: no lookup, ever, and nobody told
    assert ($TOGGLES | path join toggle-route.nu | path exists) $"timezone-auto: no route toggle in ($TOGGLES)"
    assert ($TOGGLES | path join toggle-vpn.nu | path exists) $"timezone-auto: no vpn toggle in ($TOGGLES)"
    let get = {|name| do { ^($TOGGLES | path join $"toggle-($name).nu") get } | complete | get stdout | str trim }
    let route = do $get route

    if $route not-in [direct offline] { return (if $route == "" { "route?" } else { $route }) }
    if (do $get vpn) != off { return vpn }
    null
}

def tz-valid [tz: string]: nothing -> bool {
    # the reply is the internet's
    assert not ("../../etc/passwd" =~ $TZ_SHAPE) "tz-valid: a zone may climb out of zoneinfo"
    assert ("America/Argentina/Buenos_Aires" =~ $TZ_SHAPE) "tz-valid: a zone in three parts is refused"
    # path join drops zoneinfo ahead of an absolute one
    assert not ("Europe/Berlin\n" =~ $TZ_SHAPE) "tz-valid: a line break passes as part of a zone"
    assert not ("/etc/localtime" =~ $TZ_SHAPE) "tz-valid: an absolute path passes as a zone"
    if not ($ZONEINFO | path exists) { error make {msg: $"timezone-auto: no ($ZONEINFO), every zone would be unknown"} }
    ($tz =~ $TZ_SHAPE) and (($ZONEINFO | path join $tz | path expand | path type) == file)
}

def lookup []: nothing -> any {
    assert ($LOOKUP_URL | str starts-with "https://") $"timezone-auto: anyone on the network could answer ($LOOKUP_URL)"
    assert not ($LOOKUP_URL =~ '[?&]token=') "timezone-auto: a key in the public tree"
    assert (2 * $LOOKUP_TIMEOUT + $RETRY_DELAY < 1min) "timezone-auto: status would hold the terminal for a minute"
    try { http get --full --allow-errors --max-time $LOOKUP_TIMEOUT $LOOKUP_URL } catch { null }
}

def tz-detect []: nothing -> any {
    assert ($RETRY_DELAY > 0sec) "timezone-auto: the retry would meet the same 429"
    let first = lookup

    let response = if $first != null and ($first.status == 429 or $first.status >= 500) {
        sleep $RETRY_DELAY
        lookup
    } else { $first }

    if $response == null { return null }
    let tz = if ($response.body | describe) =~ '^record' { $response.body.timezone? | default "" } else { "" }
    if ($tz | describe) != string { error make {msg: $"timezone-auto: ipinfo.io answered a timezone that is no text: ($tz | to nuon)"} }
    if $tz == "" { error make {msg: $"timezone-auto: ipinfo.io answered HTTP ($response.status) without a timezone"} }

    $tz
}

# Why detection is skipped, null when it may run: nothing reaches ipinfo.io unless the answer could be used.
def suppressed []: nothing -> any {
    # what lets the lookup out may be set by root alone, and trust ends with the boot
    assert ($ANY_NETWORK | str starts-with "/etc/") $"timezone-auto: any login could create ($ANY_NETWORK)"
    assert ($TRUSTED_NETWORK | str starts-with "/run/") $"timezone-auto: ($TRUSTED_NETWORK) outlives the link it describes"
    if (disabled-flag | path exists) { return "disabled" }
    # without base/networkmanager's home dispatcher no link is ever trusted: only any_network lets the lookup run there
    if not ($ANY_NETWORK | path exists) and (file-lines $TRUSTED_NETWORK | is-empty) { return "off a trusted network" }
    let tunnel = tunnel-up
    if $tunnel != null { return $"tunnel ($tunnel)" }
    assert (open --raw $RULES | str contains $"isInGroup\(\"($ADMIN_GROUP)\"\)") $"timezone-auto: polkit asks for another group than ($ADMIN_GROUP)"
    if not (admin) { return $"not in ($ADMIN_GROUP)" }
    null
}

def apply []: nothing -> nothing {
    if (suppressed) != null { return }
    let current = tz-current
    if $current == "" { error make {msg: "timezone-auto: timedatectl names no zone, nothing to compare with"} }
    let want = tz-detect

    if $want == null or $want == $current { return }
    if not (tz-valid $want) { error make {msg: $"timezone-auto: ipinfo.io named an unknown timezone '($want)'"} }
    ^timedatectl --no-ask-password set-timezone $want
    let set = tz-current
    if $set != $want { error make {msg: $"timezone-auto: the zone is still ($set), timedatectl did not set ($want)"} }
    # what every program but timedatectl reads
    let linked = ^readlink $LOCALTIME | str trim
    if not ($linked | str ends-with $"/($want)") { error make {msg: $"timezone-auto: ($LOCALTIME) points to ($linked), not to ($want)"} }
    notify timezone "Timezone updated" $"($current) -> ($want)" | ignore
    shell-refresh
}

# The running shell re-reads the zone through its IPC; a stopped shell (a session without the desktop group, or none
# yet) reads it at its start, so only a running one that refuses the call is a failure.
def shell-refresh []: nothing -> nothing {
    if (do { ^systemctl --user is-active --quiet quickshell.service } | complete).exit_code != 0 { return }
    let call = shell-call shell reloadTimezone | complete
    if $call.exit_code == 0 { return }
    print --stderr $"timezone-auto: the shell kept its old zone, IPC failed: ($call.stderr | str trim)"
    exit 1
}

def main []: nothing -> nothing { apply }

def "main apply" []: nothing -> nothing { apply }

def "main status" []: nothing -> nothing {
    let reason = suppressed
    assert ($reason != "") "timezone-auto: a lookup skipped without a reason"

    let detected = if $reason != null { $"\(($reason), no lookup\)" } else {
        try { tz-detect | default "(unavailable)" } catch { "(unavailable)" }
    }

    assert ($detected != "") "timezone-auto: a lookup that found nothing says so"
    print $"current:  (tz-current)"
    print $"auto:     (if (disabled-flag | path exists) { 'disabled' } else { 'enabled' })"
    print $"detected: ($detected)"
}

def "main enable" []: nothing -> nothing {
    rm --force (disabled-flag)
    assert not (disabled-flag | path exists) "timezone-auto: still disabled"
    assert ((suppressed) != disabled) "timezone-auto: enabled, and the next run still skips"
    print "timezone auto-detection enabled"
}

def "main disable" []: nothing -> nothing {
    mkdir (disabled-flag | path dirname)
    touch (disabled-flag)
    assert (disabled-flag | path exists) "timezone-auto: still enabled"
    assert ((suppressed) == disabled) "timezone-auto: disabled, and the next run looks up all the same"
    print "timezone auto-detection disabled"
}
