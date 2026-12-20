# NM dispatchers' helpers, also used by gaming/vpn-bypass's games-route; a missing binary fails, never crashes.

export use state.nu [file-lines save-atomic]
export use network.nu [HOME_NETWORK TRUSTED_NETWORK WG_IFACE lab-env lab-nets]

const POLICY_FILE = "/etc/NetworkManager/untrusted-policy"
export const LOCKDOWN_MARKER = "/run/persona-lockdown"
export const TOR_ROUTER = "/usr/local/bin/tor-router"
# core/proton/vpn's tunnel, the one source for every module, script and ruleset that names it
export const VPN_IFACE = "proton0"

export def --wrapped out [...argv: string]: nothing -> string {
    try { do { run-external ...$argv } | complete | get stdout } catch { "" }
}

export def --wrapped ok [...argv: string]: nothing -> bool {
    try { (do { run-external ...$argv } | complete).exit_code == 0 } catch { false }
}

# Runs argv, passing its stderr on when it fails.
export def --wrapped attempt [...argv: string]: nothing -> nothing {
    let r = try { do { run-external ...$argv } | complete } catch {|e| {exit_code: 1, stderr: $"($e.msg)\n"} }
    if $r.exit_code != 0 { print --stderr --no-newline $r.stderr }
}

# base/networkmanager's untrusted_policy, "" when it was never written.
export def untrusted-policy []: nothing -> string {
    file-lines $POLICY_FILE | get --optional 0 | default "" | str trim
}

# Whether a link has a device node: a nic, not a bridge, tunnel or veth.
export def link-physical [link: string]: nothing -> bool {
    $"/sys/class/net/($link)/device" | path exists
}

# A link's search and routing domains from `resolvectl domain <link>` ("Link 2 (eth0): ~lab ~."); none when it has none.
export def link-domains [link: string]: nothing -> list<string> {
    out resolvectl domain $link | str replace --regex '^[^:]*:' '' | split row --regex '\s+' | where $it != ""
}

# Moves a profile's ipv6.method between auto and disabled, the two the persona switches; any other is the user's own.
export def ipv6-method-set [uuid: string, method: string]: nothing -> nothing {
    let current = out nmcli -g ipv6.method connection show $uuid | str trim
    if $current in [auto disabled] and $current != $method { ok nmcli connection modify $uuid ipv6.method $method | ignore }
}

# `ip -4 route show default dev <link>`'s gateway.
export def route-gateway [route: string]: nothing -> any {
    $route | lines | get --optional 0 | default "" | parse --regex '^default via (?<gw>\S+)' | get --optional 0.gw
}
