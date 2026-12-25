# One HTTPS probe as the downloading user, per run: fw-egress lets NetworkManager's check out but drops user downloads.

use state.nu [state-dir save-atomic unit-active]
use proc.nu [succeeds]

# where most pinned downloads come from; DOT_NETWORK_PROBE_URL overrides it (a test's file:// or dead port)
const PROBE_URL = "https://github.com"
# a dropped SYN never answers: the connect bound is the probe's cost offline
const PROBE_TIMEOUT_S = 5
const CACHE_FILE = "online.nuon"
const RETRIED = "retried on the next apply"
export const OFFLINE_PENDING = $"offline, ($RETRIED)"
# names over plain DNS, but not over 853: resolved's strict DNS-over-TLS cannot reach its servers
export const DNS_TLS_BLOCKED = "DNS-over-TLS unreachable (port 853 blocked?)"
export const DNS_TLS_PENDING = $"offline, ($DNS_TLS_BLOCKED), ($RETRIED)"
# portmaster takes every port 53 lookup and turns resolved's DoT off; its own DoT upstream dies on a 853 drop too
export const PORTMASTER_BLOCKED = "portmaster resolves no names (its DNS-over-TLS upstream blocked?)"
export const PORTMASTER_PENDING = $"offline, ($PORTMASTER_BLOCKED), ($RETRIED)"
const PORTMASTER_UNIT = "portmaster.service"
# until the next boot; its ExecStopPost hands resolved its own DNS back
export const PORTMASTER_STOP = $"sudo systemctl stop ($PORTMASTER_UNIT)"
# a captive portal window of plain link DNS for portal_window_s; the helper takes its caller from pkexec
const PORTAL_HELPER = "/usr/local/bin/toggle-root"
const PORTAL_OPEN = $"pkexec ($PORTAL_HELPER) portal on"
const DOT_PORT = 853
# where a DNS-over-TLS server that also serves DNS-over-HTTPS (quad9) answers: tcp through, only 853 dropped
const HTTPS_PORT = 443
const DNS_PORT = 53
const CONNECT_TIMEOUT_S = 3
# bash's /dev/tcp: one tcp connect, no client of its own needed; $0 the address, $1 the port
const CONNECT = 'exec 3<>"/dev/tcp/$0/$1"'
# one length-prefixed tcp DNS query ($2) answered NOERROR with QR set: a router with its uplink down says SERVFAIL
const LOOKUP = ('exec 3<>"/dev/tcp/$0/$1" && printf "$2" >&3 && r=$(head -c 6 <&3 | od -An -tx1 | tr -d " \n") '
    + '&& [ "${#r}" = 12 ] && [ $((0x${r:8:4} & 0x800f)) = $((0x8000)) ]')
# header: id 1, RD, one question; question: type A, class IN
const QUERY_HEADER = 0x[0001 0100 0001 0000 0000 0000]
const QUERY_TAIL = 0x[00 0001 0001]
# a link resolver on this machine (portmaster, a local stub) says nothing about the network
const LOOPBACK = '^(?:127\.|::1$)'
# curl's code for a name it could not resolve, and its text for a lookup cut by its own time bound (28)
const CURL_UNRESOLVED = 6
const CURL_RESOLVE_TIMEOUT = '(?i)resolving timed out'
# a remote's outage, rate limit, unresolved name or timeout or stall, as curl, git, rust, uv, wget, go, docker word it
const REMOTE_STATUS = '(?:returned error:|http status:|status code:?|ERROR) (?<code>5\d\d|429)\b'
const REMOTE_UNRESOLVED = '(?<code2>could not resolve host|temporary failure in name resolution)'
const REMOTE_TIMEOUT = ('(?<code3>context deadline exceeded|client\.timeout exceeded'
    + '|operation timed out|connection timed out|i/o timeout|operation too slow)')
const REMOTE_TRANSIENT = $"\(?i\)($REMOTE_STATUS)|($REMOTE_UNRESOLVED)|($REMOTE_TIMEOUT)"

def probe [url: string]: nothing -> record {
    do { ^curl --silent --show-error --head --output /dev/null --connect-timeout $PROBE_TIMEOUT_S --max-time $PROBE_TIMEOUT_S $url } | complete
}

def reachable [address: string, port: int]: nothing -> bool {
    succeeds timeout $CONNECT_TIMEOUT_S bash -c $CONNECT $address $port
}

# name's A query as a tcp DNS message, in printf's \xHH escapes.
def query-escaped [name: string]: nothing -> string {
    let labels = $name | split row "." | each {|l| ($l | str length | into binary | bytes at 0..0) ++ ($l | encode utf8) }
    let message = $labels | reduce --fold $QUERY_HEADER {|l, acc| $acc ++ $l } | $in ++ $QUERY_TAIL
    let length = $message | bytes length | into binary --endian big | bytes at (-2)..
    $length ++ $message | encode hex | split chars | chunks 2 | each { $"\\x($in | str join)" } | str join
}

def answers [address: string]: nothing -> bool {
    let name = $PROBE_URL | url parse | get host
    succeeds timeout $CONNECT_TIMEOUT_S bash -c $LOOKUP $address $DNS_PORT (query-escaped $name)
}

# portmaster runs and a link routes: its interception, not a missing link, is what keeps names from resolving.
def portmaster-filtering []: nothing -> bool {
    (unit-active $PORTMASTER_UNIT) and (do { ^ip -o route show default } | complete | get stdout | str trim | is-not-empty)
}

def server-bare []: string -> string { split row "#" | first | split row "%" | first }

# resolved's first global DNS server, bare, null unless that section runs strict DNS-over-TLS; status: resolvectl's.
export def resolved-tls-server [status: string]: nothing -> any {
    let global = $status | lines | skip until { ($in | str trim) == "Global" } | skip 1 | take while { ($in | str trim) != "" }
        | parse --regex '^\s*(?<key>[^:]+?):\s+(?<value>.*)$'

    let protocols = $global | where key == Protocols | get --optional 0.value | default ""
    if "+DNSOverTLS" not-in ($protocols | split row " ") { return null }
    let current = $global | where key == "Current DNS Server" | get --optional 0.value
    let listed = $global | where key == "DNS Servers" | get --optional 0.value | default "" | split row " " | where $it != ""
    let server = $current | default ($listed | get --optional 0)

    if $server == null { return null }

    $server | server-bare
}

# The DNS servers resolved's link sections name, bare, loopback ones dropped, each once; status: resolvectl's.
export def resolved-link-servers [status: string]: nothing -> list<string> {
    $status | lines | skip until { $in =~ '^Link \d+ ' }
        | parse --regex '^\s*(?:Current DNS Server|DNS Servers):\s+(?<value>.*)$' | get value
        | each { split row " " } | flatten | where $it != "" | each { server-bare } | where $it !~ $LOOPBACK | uniq
}

# Why a failed probe left this machine offline, a pending text: portmaster, 853 dropped on a live network, else none.
export def offline-pending [probe: record, status: string, reach: closure, answers: closure, filtering: closure]: nothing -> string {
    let unresolved = $probe.exit_code == $CURL_UNRESOLVED or ($probe.stderr =~ $CURL_RESOLVE_TIMEOUT)
    if not $unresolved { return $OFFLINE_PENDING }
    if (do $filtering) { return $PORTMASTER_PENDING }
    let server = resolved-tls-server $status
    if $server == null or (do $reach $server $DOT_PORT) { return $OFFLINE_PENDING }
    # each a bounded connect, asked at once: a dropped one costs CONNECT_TIMEOUT_S, not one per server
    let evidence = [{ do $reach $server $HTTPS_PORT }] ++ (resolved-link-servers $status | each {|link| { do $answers $link } })
    if ($evidence | par-each { do $in } | any { $in }) { $DNS_TLS_PENDING } else { $OFFLINE_PENDING }
}

# The way to names on a network that drops 853: {why, command}; --portal adds the captive portal window if installed.
def dns-tls-escape [--portal]: nothing -> record {
    let why = $"($DNS_TLS_BLOCKED): allow tcp 853 out on this network"
    if not $portal or not ($PORTAL_HELPER | path exists) { return {why: $"($why).", command: null} }
    {why: $"($why), or use plain DNS on this link for a captive portal window and apply within it:", command: $PORTAL_OPEN}
}

# {why, command} for pending lines naming why no name resolves, or null; portmaster first, a blocked 853 next run.
export def offline-escape [lines: list<string>, --portal]: nothing -> any {
    if ($lines | any { str contains $PORTMASTER_BLOCKED }) {
        return {why: $"($PORTMASTER_BLOCKED): stop it until the next boot and apply:", command: $PORTMASTER_STOP}
    }
    if ($lines | any { str contains $DNS_TLS_BLOCKED }) { dns-tls-escape --portal=$portal } else { null }
}

# Whether a pending text waits on the network: offline, or a remote's outage (remote-pending).
export def pending-is-network [text: string]: nothing -> bool {
    ($text | str starts-with "offline") or ($text =~ $"^the remote .*, ($RETRIED)$")
}

def check [url: string]: nothing -> record {
    let probed = probe $url
    if $probed.exit_code == 0 { return {online: true, pending: ""} }
    let status = do { ^resolvectl status } | complete | get stdout
    let pending = offline-pending $probed $status {|address, port| reachable $address $port } {|address| answers $address } { portmaster-filtering }

    {online: false, pending: $pending}
}

# The pending text for a download failure the remote caused (outage, rate limit, block of this exit), else null.
export def remote-pending [error: string]: nothing -> any {
    let found = $error | parse --regex $REMOTE_TRANSIENT | get --optional 0
    if $found == null { return null }

    let what = if ($found.code | is-not-empty) {
        $"answered ($found.code)"
    } else if ($found.code3 | is-not-empty) { "timed out" } else { "did not resolve" }

    $"the remote ($what), ($RETRIED)"
}

# {online, pending}, asked once per run (DOT_RUN_ID) and probe url; outside a run, every call asks.
def network-check []: nothing -> record {
    let url = $env.DOT_NETWORK_PROBE_URL? | default $PROBE_URL
    let run = $env.DOT_RUN_ID? | default ""

    if $run == "" { return (check $url) }
    let cache = state-dir | path join $CACHE_FILE
    let known = try { open $cache } catch { null }

    if $known != null and $known.run? == $run and $known.url? == $url and $known.pending? != null {
        return ($known | select online pending)
    }

    let checked = check $url
    # an unwritable cache only means asking again
    try { {run: $run, url: $url, ...$checked} | to nuon | save-atomic $cache }

    $checked
}

export def network-online []: nothing -> bool { (network-check).online }

# What a download waits with while offline, null online.
export def network-offline []: nothing -> any {
    let checked = network-check
    if $checked.online { null } else { $checked.pending }
}
