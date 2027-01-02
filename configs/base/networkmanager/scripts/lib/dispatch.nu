# NM dispatchers' helpers, also used by gaming/vpn-bypass's games-route; a missing binary fails, never crashes.

use std/assert
export use state.nu [file-lines save-atomic]
export use network.nu [HOME_NETWORK TRUSTED_NETWORK WG_IFACE lab-env lab-nets]

const POLICY_FILE = "/etc/NetworkManager/untrusted-policy"
export const LOCKDOWN_MARKER = "/run/persona-lockdown"
export const TOR_ROUTER = "/usr/local/bin/tor-router"
# core/proton/vpn's tunnel, the one source for every module, script and ruleset that names it
export const VPN_IFACE = "proton0"
# core/eduvpn's tunnel, named by the client itself (translation_domain in its variants.py)
export const EDUVPN_IFACE = "eduVPN"

# A call that cannot run reads as empty output here, and as a failure in ok: only an assertion tells the two apart.
export def --wrapped out [...argv: string]: nothing -> string {
    assert ($argv | is-not-empty) "out: no program"
    assert ($argv.0 !~ '\s') $"out: ($argv.0 | to nuon) is a command line in one word"
    assert ($argv.0 !~ '^-') $"out: ($argv.0) is a flag, taken for the program"
    try { do { run-external ...$argv } | complete | get stdout } catch { "" }
}

export def --wrapped ok [...argv: string]: nothing -> bool {
    assert ($argv | is-not-empty) "ok: no program"
    assert ($argv.0 !~ '\s') $"ok: ($argv.0 | to nuon) is a command line in one word"
    assert ($argv.0 !~ '^-') $"ok: ($argv.0) is a flag, taken for the program"
    try { (do { run-external ...$argv } | complete).exit_code == 0 } catch { false }
}

# Runs argv, passing its stderr on when it fails.
export def --wrapped attempt [...argv: string]: nothing -> nothing {
    assert ($argv | is-not-empty) "attempt: no program"
    assert ($argv.0 !~ '\s') $"attempt: ($argv.0 | to nuon) is a command line in one word"
    assert ($argv.0 !~ '^-') $"attempt: ($argv.0) is a flag, taken for the program"
    let r = try { do { run-external ...$argv } | complete } catch {|e| {exit_code: 1, stderr: $"($e.msg)\n"} }
    if $r.exit_code != 0 { print --stderr --no-newline $r.stderr }
}

# base/networkmanager's untrusted_policy, "" when it was never written.
export def untrusted-policy []: nothing -> string {
    file-lines $POLICY_FILE | get --optional 0 | default "" | str trim
}

# Whether a link has a device node: a nic, not a bridge, tunnel or veth.
export def link-physical [link: string]: nothing -> bool {
    assert ($link !~ '/') $"link-physical: ($link) is a path, not a link"
    $"/sys/class/net/($link)/device" | path exists
}

# A link's search and routing domains from `resolvectl domain <link>` ("Link 2 (eth0): ~lab ~."); none when it has none.
export def link-domains [link: string]: nothing -> list<string> {
    # without one resolvectl lists every link's
    assert ($link != "") "link-domains: no link"
    assert ($link !~ '\s') $"link-domains: more than one link in ($link)"
    out resolvectl domain $link | str replace --regex '^[^:]*:' '' | split row --regex '\s+' | where $it != ""
}

# Moves a profile's ipv6.method between auto and disabled, the two the persona switches; any other is the user's own.
export def ipv6-method-set [uuid: string, method: string]: nothing -> nothing {
    assert ($method in [auto disabled]) $"ipv6-method-set: ($method) is the user's own to set"
    assert ($uuid !~ '\s') $"ipv6-method-set: ($uuid) is more than one profile"
    assert ($uuid !~ '^-') $"ipv6-method-set: ($uuid) is a flag to nmcli"
    let current = out nmcli -g ipv6.method connection show $uuid | str trim
    if $current in [auto disabled] and $current != $method { ok nmcli connection modify $uuid ipv6.method $method | ignore }
}

# `ip -4 route show default dev <link>`'s gateway.
export def route-gateway [route: string]: nothing -> any {
    let first = $route | lines | get --optional 0 | default ""
    assert ($first == "" or $first =~ '^(\w+ )?default\b') $"route-gateway: ($first) is no default route"
    $first | parse --regex '^default via (?<gw>\S+)' | get --optional 0.gw
}
