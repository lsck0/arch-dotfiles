# Pool of isolated tor SOCKS ports on lo for toggle-anonymous-socks.

use ../../../../scripts/lib/state.nu [admin unit-active xdg]

# each overridable as ANONYMOUS_SOCKS_<KEY>, in ~/.config/anonymous-socks/config or, over it, in the env
const DEFAULTS = {
    PORT: 9061, RATE: 0, TOR_BIN: tor, POOL_SIZE: 10, CONTROL_PORT: 9161, MAX_CIRCUIT_DIRTINESS: 600, PERSONA: 1
    PERSONA_OS: windows, TOR_CHECK_URL: "https://check.torproject.org/api/ip"
}
const TOR_UNIT = "anonymous-socks-tor.service"
export const SLICE = "anonsocks.slice"
const ISOLATION = "IsolateSOCKSAuth IsolateDestAddr IsolateDestPort"
const TOGGLE_ROOT = "/usr/local/bin/toggle-root"
const PERSONA_TTL = {windows: 128, macos: 64, ios: 64, linux: 64, android: 64}
const PC_READ_TIMEOUT_MS = 15000
const PC_CONNECT_TIMEOUT_MS = 8000
const CHECK_TIMEOUT_S = "15"
const CONTROL_TIMEOUT_S = "5"
const BOOTSTRAP_TIMEOUT = 60sec
const BOOTSTRAP_POLL = 2sec

def settings []: nothing -> record {
    let file = $env.ANONYMOUS_SOCKS_CONF? | default (xdg config anonymous-socks config)

    let from_env = $DEFAULTS | columns | reduce --fold {} {|k, acc|
        let v = $env | get --optional $"ANONYMOUS_SOCKS_($k)"
        if $v == null { $acc } else { $acc | insert $k $v }
    }

    let from_file = if ($file | path exists) {
        open --raw $file | lines | each { split row "#" | first | str trim }
        | parse --regex '^ANONYMOUS_SOCKS_(?<k>\w+)=(?<v>.*)$'
        | reduce --fold {} {|r, acc| $acc | upsert $r.k ($r.v | str trim --char '"') }
    } else { {} }

    let s = $DEFAULTS | merge $from_file | merge $from_env
    let datadir = $env.ANONYMOUS_SOCKS_TOR_DATADIR? | default (xdg runtime anonymous-socks-tor)

    $s | merge {
        PORT: ($s.PORT | into int), RATE: ($s.RATE | into int), POOL_SIZE: ($s.POOL_SIZE | into int)
        PERSONA: ($s.PERSONA | into string), DATADIR: $datadir
        PC_CONF: ($env.ANONYMOUS_SOCKS_PROXYCHAINS_CONF? | default (xdg runtime anonymous-socks-proxychains.conf))
        VERIFIED: (xdg runtime anonymous-socks.verified)
    }
}

def pool-ports [s: record]: nothing -> list<int> { 0..<$s.POOL_SIZE | each { $s.PORT + $in } }

def err [text: string]: nothing -> nothing { print -e $"anonymous-socks: ($text)" }

# Whether our tor owns every pool port; another user's listener on one would get every proxied connection.
def is-up [s: record]: nothing -> bool {
    let pid = do { ^systemctl --user show -p MainPID --value $TOR_UNIT } | complete | get stdout | str trim
    if not ($pid =~ '^[1-9][0-9]*$') { return false }

    let listeners = ^ss -tlnpH | lines | parse --regex '^\S+\s+\S+\s+\S+\s+\S*:(?<port>\d+)\s+\S+\s*(?<proc>.*)$'
        | update port { into int }

    pool-ports $s | all {|p|
        let on = $listeners | where port == $p
        ($on | is-not-empty) and ($on | all { $in.proc | str contains $"pid=($pid)," })
    }
}

# Refuses a non-admin before pkexec reaches polkit, so the bar never shows a password prompt.
def root-netfilter [...args: string]: nothing -> nothing {
    if not (admin) { error make {msg: "the netfilter guard needs an admin"} }
    ^pkexec $TOGGLE_ROOT anonsocks ...$args
}

def rate-on [s: record]: nothing -> nothing {
    if $s.RATE <= 0 { return }
    if (which nft | is-empty) { return (err "nft missing, running without rate cap") }

    root-netfilter rate-on ($s.PORT | into string) ($s.POOL_SIZE | into string) ($s.RATE | into string)
}

def persona-on [s: record]: nothing -> nothing {
    if $s.PERSONA != "1" { return }

    let ttl = $PERSONA_TTL | get --optional $s.PERSONA_OS
    if $ttl == null { return (err $"unknown persona '($s.PERSONA_OS)', persona off") }

    let cgroup = ^systemctl --user show --property=ControlGroup --value $TOR_UNIT | str trim
        | str trim --left --char "/"
    if $cgroup == "" { return (err $"no cgroup for ($TOR_UNIT), persona off") }

    root-netfilter persona-on ($ttl | into string) $cgroup
}

# False on any doubt, so a gating caller fails closed.
def check-port [s: record, port: int]: nothing -> bool {
    let proxy = $"127.0.0.1:($port)"
    let got = do { ^curl -fsS --max-time $CHECK_TIMEOUT_S --socks5-hostname $proxy $s.TOR_CHECK_URL } | complete
    if $got.exit_code != 0 { err $"no route to ($s.TOR_CHECK_URL) through :($port)"; return false }
    let body = try { $got.stdout | from json } catch { {} }

    if ($body.IsTor? | default false) != true {
        err $":($port) exit is not a Tor node: fail closed \(($got.stdout | str trim)\)"
        return false
    }

    print $"anonymous-socks ok: :($port) tor exit ($body.IP? | default unknown)"
    true
}

def check-all [s: record]: nothing -> bool {
    if not (is-up $s) { err $"tunnel down on 127.0.0.1:($s.PORT)"; return false }
    pool-ports $s | par-each { check-port $s $in } | all { $in }
}

# Errors unless every pool port exits through a verified tor node.
export def anonymous-socks-check []: nothing -> nothing {
    if not (check-all (settings)) { error make {msg: "anonymous-socks: check failed"} }
}

# Where up writes the pool's proxychains config.
export def anonymous-socks-proxyconf-path []: nothing -> path { (settings).PC_CONF }

export def anonymous-socks-proxylist []: nothing -> string {
    ["[ProxyList]"] ++ (pool-ports (settings) | each { $"socks5 127.0.0.1 ($in)" }) | to text
}

# The proxychains config for the pool: round_robin with chain_len 1, so each connection exits on the next port.
export def anonymous-socks-proxyconf []: nothing -> string {
    [
        ("# generated by anonymous-socks on up, regenerated each time, do not edit by hand; round_robin + chain_len 1: "
            + "one proxy per connection, so requests spread across the pool")
        round_robin "chain_len = 1" proxy_dns
        $"tcp_read_time_out ($PC_READ_TIMEOUT_MS)" $"tcp_connect_time_out ($PC_CONNECT_TIMEOUT_MS)"
    ] | str join "\n" | $"($in)\n(anonymous-socks-proxylist)"
}

# Stops the slice before the guard goes, so nothing in it continues unguarded.
export def anonymous-socks-down []: nothing -> nothing {
    let s = settings

    let stopped = ^systemctl --user stop $SLICE | complete

    if $stopped.exit_code != 0 {
        err $"the slice did not stop, so its guard stays: ($stopped.stderr | str trim)"
        return
    }

    try { root-netfilter nft-off } catch { err "the netfilter guard stays in place" }
    try { root-netfilter persona-off } catch { err "the persona marks stay in place" }

    rm --force $s.PC_CONF $s.VERIFIED
    # a unit that is not loaded fails the stop too, so its state decides
    do { ^systemctl --user stop $TOR_UNIT } | complete | ignore
    if (unit-active --user $TOR_UNIT) { err $"($TOR_UNIT) did not stop, its ports stay open" }
}

def start [s: record]: nothing -> nothing {
    try {
        ^systemctl --user start $SLICE
        root-netfilter egress-on
    } catch {|e| error make {msg: $"egress guard failed, not starting: ($e.msg)"} }

    mkdir $s.DATADIR
    chmod 700 $s.DATADIR

    let socks = pool-ports $s | enumerate
        | each { [--SocksPort $"127.0.0.1:($in.item) ($ISOLATION) SessionGroup=($in.index)"] }
        | flatten

    (^systemd-run --user --quiet --collect $"--unit=($TOR_UNIT)" (which $s.TOR_BIN | get 0.path)
        -f ($s.DATADIR | path join torrc) --ignore-missing-torrc
        --defaults-torrc ($s.DATADIR | path join torrc-defaults) --ignore-missing-torrc
        --RunAsDaemon 0 ...$socks --ControlPort $"127.0.0.1:($s.CONTROL_PORT)" --CookieAuthentication 1
        --MaxCircuitDirtiness ($s.MAX_CIRCUIT_DIRTINESS | into string) --DataDirectory $s.DATADIR --Log "notice stderr")

    rate-on $s
    persona-on $s

    let deadline = (date now) + $BOOTSTRAP_TIMEOUT
    while not (check-all $s) {
        if (date now) >= $deadline { error make {msg: $"verification failed after ($BOOTSTRAP_TIMEOUT), tearing down"} }
        sleep $BOOTSTRAP_POLL
    }

    anonymous-socks-proxyconf | save --force $s.PC_CONF
    touch $s.VERIFIED
}

# Starts tor with the egress guard, waits until every port verifies, then writes the proxychains config.
export def anonymous-socks-up []: nothing -> nothing {
    let s = settings

    if (which $s.TOR_BIN | is-empty) {
        error make {msg: "tor not found (set ANONYMOUS_SOCKS_TOR_BIN or: dot apply base/tor)"}
    }

    if ($s.VERIFIED | path exists) and (is-up $s) { return (err "already up") }
    if (unit-active --user $TOR_UNIT) {
        err "unverified instance running, restarting it"
        anonymous-socks-down
    }

    rm --force $s.VERIFIED
    try { start $s } catch {|e| anonymous-socks-down; error make $e }

    print $"anonymous-socks up: ($s.POOL_SIZE) ports, round-robin config at ($s.PC_CONF)"
}

# "on" or "off" from the verified marker and the listeners, without a tor round trip (that took 24s).
export def anonymous-socks-status []: nothing -> string {
    let s = settings
    if ($s.VERIFIED | path exists) and (is-up $s) { "on" } else { "off" }
}

export def anonymous-socks-newnym []: nothing -> nothing {
    let s = settings
    if not (is-up $s) { error make {msg: "tunnel down"} }

    let cookie = $s.DATADIR | path join control_auth_cookie
    if not ($cookie | path exists) { error make {msg: $"control cookie unreadable at ($cookie)"} }

    let hex = open --raw $cookie | into binary | encode hex | str lowercase
    let replies = $"AUTHENTICATE ($hex)\r\nSIGNAL NEWNYM\r\nQUIT\r\n"
        | do { ^curl -sS --max-time $CONTROL_TIMEOUT_S $"telnet://127.0.0.1:($s.CONTROL_PORT)" } | complete

    if $replies.exit_code != 0 { error make {msg: $"no control port on :($s.CONTROL_PORT)"} }

    let head = $replies.stdout | lines | first 2
    if ($head | length) != 2 or not ($head | all { str starts-with "250" }) {
        error make {msg: $"newnym: control refused \(($head | str join ' ')\)"}
    }

    print "newnym: fresh circuits requested"
}
