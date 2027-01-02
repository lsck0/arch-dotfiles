#!/usr/bin/env -S nu --no-config-file
# In unprivileged namespaces: the kill switch loads without a tor user, the knock opens ssh, devtools resets strangers.

use std/assert
use module.nu [decls-flatten text-render]
use mod.nu [system devtools-guard devtools-port-args]
use ../networkmanager/scripts/lib/dispatch.nu [EDUVPN_IFACE VPN_IFACE]

const HERE = path self .
const UNIT = $HERE | path join services fw-egress.service
const INBOUND_UNIT = $HERE | path join services fw-inbound.service
const LOAD = $HERE | path join scripts fw-load.sh
const LOAD_TARGET = "/usr/local/bin/fw-load"
const RULESET = $HERE | path join config fw-egress.nft
const ESCAPES = {fetch_uid: alpm, resolver_uid: systemd-resolve, timesync_uid: systemd-timesync}
const INBOUND = $HERE | path join config fw-inbound.nft
const INBOUND_VALUES = {
    SSH_KNOCK_WINDOW: "1h", SSH_PORT: "2222", SSH_RATE: "10/minute burst 10 packets"
    KNOCK_1: "7001", KNOCK_2: "7002", KNOCK_3: "7003", SSH_RULE_PREFIX: ""
}
const DEVTOOLS_UNIT = $HERE | path join services fw-devtools.service
const DEVTOOLS_RULESET = $HERE | path join config fw-devtools.nft
const DEVTOOLS_LOAD = $HERE | path join scripts fw-devtools-load.sh
const DEVTOOLS_LOAD_TARGET = "/usr/local/bin/fw-devtools-load"
const DEVTOOLS_PORT = 9234
# a socket-activated proxy's port and the backend it forwards to (llm/ollama's 11434 and 11435)
const PROXY_PORT = 9235
const BACKEND_PORT = 9236
# a uid no login has, standing in for a service user
const FOREIGN_UID = 4242
# the login uid range the unit falls back to without an owner record
const LOGIN_UID_MIN = 1000
# a rate low enough to cross in a few connections
const PROBE_RATE = "4/minute burst 4 packets"
const HOST_ADDRESS = "10.77.0.1"
const PEER_ADDRESS = "10.77.0.2"
# a dropped SYN is waited out, a refused one (accepted, nothing listening) answers at once
const CONNECT_TIMEOUT = "0.2"
const EXIT_TIMEOUT = 124
const LOCKDOWN = $HERE | path join config fw-lockdown.nft
const LOCKDOWN_UNIT = $HERE | path join services fw-lockdown.service
const PENTEST_IFACE = "tun0"
const PENTEST_LINKS = 'elements = { "tun0" }'
const INBOUND_TARGET = "/etc/nftables.d/fw-inbound.nft"
# fw-inbound's trusted-link accept, ssh_flood drop, ssh_allowed accept and three knock rules
const SSH_RULES = 6

# fw-load's run for table (egress or inbound), its paths pointed at rules (the rulesets' dir) and trusted_network;
# the unit's ExecStart and ExecReload must both be that load.
def load-command [unit: path, table: string, rules: path, trusted_network: path]: nothing -> string {
    let lines = open --raw $unit | lines

    for key in [ExecStart ExecReload] {
        assert equal ($lines | where ($it | str starts-with $"($key)=")) [$"($key)=($LOAD_TARGET) ($table)"] (
            $"($unit | path basename): ($key) is not fw-load ($table)"
        )
    }

    let script = open --raw $LOAD
        | str replace --all "rules=/etc/nftables.d" $"rules=($rules)" | str replace --all /usr/sbin/nft nft
        | str replace --all /run/trusted-network $trusted_network
    # a subshell, as fw-load ends in exec and the caller lists the table after it
    $"\(set -- ($table)\n($script)\n\)"
}

def set-elements [ruleset: list, name: string]: nothing -> list {
    $ruleset | where { $in.set?.name? == $name } | get 0.set.elem? | default []
}

def load [command: string, path_dirs: list<path>]: nothing -> list {
    let r = with-env {PATH: ($path_dirs ++ $env.PATH)} { ^unshare -rn sh -c $"($command)\nnft -j list table inet fw_egress" | complete }
    assert ($r.exit_code == 0) $"load failed: ($r.stderr)"

    $r.stdout | from json | get nftables
}

# fw-inbound.nft as the module renders it, loaded by fw-load with eth9 trusted: tun0 is in its set only with
# pentest_listeners.
def inbound-rules [pentest_links: string]: nothing -> string {
    let dir = mktemp --directory --tmpdir dot-nftables-test-XXXXXX
    open --raw $INBOUND | text-render ($INBOUND_VALUES | merge {PENTEST_LINKS: $pentest_links})
    | save ($dir | path join fw-inbound.nft)
    let trusted_network = $dir | path join trusted-network
    "eth9\n" | save $trusted_network

    let command = load-command $INBOUND_UNIT inbound $dir $trusted_network
    let r = ^unshare -rn sh -c $"($command)\nnft -j list table inet fw" | complete
    rm --recursive --force $dir

    assert ($r.exit_code == 0) $"fw-inbound does not load \(pentest '($pentest_links)'\): ($r.stderr)"
    let ruleset = $r.stdout | from json | get nftables
    assert equal (set-elements $ruleset trusted_links) [eth9] "fw-inbound's trusted_links did not take /run/trusted-network"
    $ruleset | to json --raw
}

# Per attempt from a peer namespace: through (refused at once) or dropped (timed out), then the ruleset's sets.
const PEER_PROBE = 'set -e
ip link set lo up
unshare -n sleep 30 &
peer=$!
trap "kill $peer" EXIT
sleep 0.1
ip link add va type veth peer name vb netns $peer
ip addr add @HOST@/24 dev va
ip link set va up
nsenter -t $peer -n sh -c "ip link set lo up; ip addr add @PEER@/24 dev vb; ip link set vb up"
nft -f @RULES@
@TRUSTED@
set +e
for port in @PORTS@; do
	nsenter -t $peer -n timeout @T@ bash -c "echo > /dev/tcp/@HOST@/$port" 2>/dev/null
	echo "$port $?" >&2
done
nft -j list table inet fw'

def peer-probe [values: record, ports: list<int>, --trusted]: nothing -> record {
    let rules = mktemp --tmpdir dot-nftables-test-XXXXXX.nft
    open --raw $INBOUND | text-render $values | save --force $rules

    let script = $PEER_PROBE | text-render {
        HOST: $HOST_ADDRESS PEER: $PEER_ADDRESS RULES: $rules PORTS: ($ports | str join " ") T: $CONNECT_TIMEOUT
        TRUSTED: (if $trusted { 'nft add element inet fw trusted_links { "va" }' } else { "" })
    }

    let r = ^unshare -rn bash -c $script | complete
    rm --force $rules

    assert ($r.exit_code == 0) $"peer probe failed: ($r.stderr)"
    let through = $r.stderr | lines | parse "{port} {rc}" | each { ($in.rc | into int) != $EXIT_TIMEOUT }

    {through: $through, ruleset: ($r.stdout | from json | get nftables)}
}

# Knocks, then sshd's port: through only after the three knocks in order, and past ssh_rate dropped per source.
def inbound-knock []: nothing -> nothing {
    let v = $INBOUND_VALUES | merge {PENTEST_LINKS: "", SSH_RATE: $PROBE_RATE}
    let ssh = $v.SSH_PORT | into int
    let k = [$v.KNOCK_1 $v.KNOCK_2 $v.KNOCK_3] | each { into int }

    let cases = [
        [what knocks through];
        ["no knock" [] false]
        ["the knock" $k true]
        ["the knock reversed" ($k | reverse) false]
        ["two of three" ($k | first 2) false]
        ["the last two" ($k | skip 1) false]
    ]

    for c in $cases {
        let got = peer-probe $v ($c.knocks ++ [$ssh]) | get through | last
        assert equal $got $c.through $"fw-inbound: ($c.what): sshd's port (if $got { 'reached' } else { 'dropped' })"
    }

    let off = peer-probe ($v | merge {SSH_RULE_PREFIX: "# "}) ($k ++ [$ssh]) | get through | last
    assert not $off "fw-inbound: the knock reached sshd's port with base/ssh.server off"

    let lan = peer-probe --trusted $v [$ssh 22]
    assert equal $lan.through [true false] "fw-inbound: a trusted link must reach sshd's port unknocked and not 22"

    let lan_off = peer-probe --trusted ($v | merge {SSH_RULE_PREFIX: "# "}) [$ssh] | get through | last
    assert not $lan_off "fw-inbound: a trusted link reached sshd's port with base/ssh.server off"

    let flood = peer-probe $v ($k ++ (1..8 | each { $ssh }))
    let attempts = $flood.through | skip 3
    assert (($attempts | first) and not ($attempts | last)) $"fw-inbound: knocked source past ssh_rate: ($attempts | to nuon)"

    let flooded = set-elements $flood.ruleset ssh_flood | each { if ($in | describe) =~ record { $in.elem.val } else { $in } }
    assert ($PEER_ADDRESS in $flooded) "fw-inbound: the knocked source is not in ssh_flood"
}

# Lockdown enabled, the inbound ruleset only a trusted link's start, lockdown's input chain dropping by policy.
def lockdown-default []: nothing -> nothing {
    let cfg = {
        ssh_knock_window: "1h", ssh_rate: "30/minute burst 30 packets", pentest_listeners: false
        deps: {"base/ssh": {server: true, port: 2222, knock: [7001 7002 7003]}, "base/networkmanager": {untrusted_policy: lockdown-tor}}
    }

    # the engine runs a verb in its module dir, where its sources are
    let units = with-env {FORM_FACTOR: desktop} { cd $HERE; system $cfg } | decls-flatten | where kind == unit

    # sshd's flood, accept and three knock rules, as the system verb renders them with base/ssh.server
    let ssh_rules = {|server|
        with-env {FORM_FACTOR: desktop} { cd $HERE; system ($cfg | upsert deps."base/ssh".server $server) }
        | decls-flatten | where target == $INBOUND_TARGET | get 0.content | lines
        | where { $in =~ 'dport (2222|7001|7002|7003) ' } | each { str trim }
    }

    let on = do $ssh_rules true
    assert (($on | length) == $SSH_RULES and not ($on | any { str starts-with "#" })) $"sshd's rules with the server on: ($on | to nuon)"

    let off = do $ssh_rules false
    assert (($off | length) == $SSH_RULES and ($off | all { str starts-with "# " })) $"sshd's rules with the server off: ($off | to nuon)"

    let state = {|u| $units | where target == $u | get --optional 0.state }
    assert equal (do $state fw-lockdown.service) enabled "fw-lockdown.service is not enabled"
    assert equal (do $state fw-inbound.service) disabled "fw-inbound.service is not disabled"

    let unit = open --raw $LOCKDOWN_UNIT
    assert ($unit =~ '(?m)^WantedBy=multi-user\.target$' and $unit =~ '(?m)^Conflicts=fw-inbound\.service$') (
        "fw-lockdown.service is not wanted at boot or does not displace fw-inbound"
    )

    let r = ^unshare -rn sh -c $"nft -f ($LOCKDOWN) && nft -j list chain inet fw input" | complete
    assert ($r.exit_code == 0) $"fw-lockdown does not load: ($r.stderr)"

    let policy = $r.stdout | from json | get nftables | where { $in.chain? != null } | get 0.chain.policy
    assert equal $policy drop "fw-lockdown's input policy is not drop"
}

# The inbound units' stop keeps the table while the other ruleset is about to replace it, and drops it on a plain stop.
def drop-swap []: nothing -> nothing {
    for unit in [$INBOUND_UNIT $LOCKDOWN_UNIT] {
        assert ($"ExecStop=($LOAD_TARGET) drop" in (open --raw $unit | lines)) $"($unit | path basename): another stop"
    }

    let dir = mktemp --directory --tmpdir dot-nftables-test-XXXXXX
    "#!/bin/sh\n[ \"$JOBS\" != unreadable ] || exit 1\necho \"$JOBS\"\n" | save ($dir | path join systemctl)
    ^chmod +x ($dir | path join systemctl)

    for c in [
        [jobs kept];
        ["1 fw-lockdown.service stop  running\n2 fw-inbound.service  start waiting" true]
        ["1 fw-inbound.service stop running\n2 fw-lockdown.service start waiting" true]
        ["1 fw-inbound.service restart running" true]
        ["1 fw-inbound.service stop running\n2 tor-router.service start waiting" false]
        ["" false]
        [unreadable true]
    ] {
        let script = $"nft -f ($LOCKDOWN) && sh ($LOAD) drop && nft list tables"
        let r = with-env {PATH: ($env.PATH | prepend $dir), JOBS: $c.jobs} { ^unshare -rn sh -c $script | complete }
        assert equal $r.exit_code 0 $"fw-load drop failed: ($r.stderr)"
        assert equal ($r.stdout | str contains "table inet fw") $c.kept $"fw-load drop with jobs ($c.jobs | to nuon)"
    }

    rm --recursive --force $dir
}

# fw-devtools' ruleset copied with the include pointed at dir; ExecStart and ExecReload must both run it.
def devtools-load [dir: path, owners: path]: nothing -> list {
    let lines = open --raw $DEVTOOLS_UNIT | lines

    for key in [ExecStart ExecReload] {
        assert ($"($key)=($DEVTOOLS_LOAD_TARGET)" in $lines) $"fw-devtools: ($key) is not ($DEVTOOLS_LOAD_TARGET)"
    }

    let ruleset = $dir | path join fw-devtools.nft
    open --raw $DEVTOOLS_RULESET | str replace /etc/nftables.d/devtools.d ($dir | path join ports) | save --force $ruleset

    let command = open --raw $DEVTOOLS_LOAD
        | str replace --all /etc/nftables.d/fw-devtools.nft $ruleset | str replace --all /usr/sbin/nft nft
        | str replace --all /var/lib/dotfiles/owners $owners

    let r = ^unshare -rn sh -c $"($command)\nnft -j list table inet fw_devtools" | complete
    assert ($r.exit_code == 0) $"fw-devtools does not load: ($r.stderr)"

    $r.stdout | from json | get nftables
}

# Connects to a listener on DEVTOOLS_PORT in a namespace holding fw-devtools with owner_uid {uid}: whether it got in.
# The listener says when it listens: a fixed head start loses to a slow python start under lint's load, refused.
const DEVTOOLS_PROBE = 'ip link set lo up
nft -f @RULES@ && nft add element inet fw_devtools owner_uid { @UID@ } || exit 2
coproc python3 -I -c "import socket, time
s = socket.socket(); s.bind((\"127.0.0.1\", @PORT@)); s.listen(); print(flush=True); time.sleep(3)"
read -r -t 10 -u "${COPROC[0]}" || exit 2
timeout 1 bash -c "echo > /dev/tcp/127.0.0.1/@PORT@" 2>/dev/null
rc=$?
kill $COPROC_PID
exit $rc'

def devtools-reaches [ruleset: path, uid: int]: nothing -> bool {
    let script = $DEVTOOLS_PROBE | text-render {RULES: $ruleset, UID: $uid, PORT: $DEVTOOLS_PORT}
    let r = ^unshare -rn bash -c $script | complete
    assert ($r.exit_code in [0 1]) $"fw-devtools probe failed: ($r.stderr)"
    $r.exit_code == 0
}

def devtools []: nothing -> nothing {
    let dir = mktemp --directory --tmpdir dot-nftables-test-XXXXXX
    let ports = $dir | path join ports
    mkdir $ports

    let guard = with-env {FORM_FACTOR: desktop} { devtools-guard fluxer $DEVTOOLS_PORT } | decls-flatten | get 0
    assert equal $guard.target /etc/nftables.d/devtools.d/fluxer.nft "devtools-guard writes outside fw-devtools' include"
    $guard.content | save ($ports | path join fluxer.nft)
    assert equal (with-env {FORM_FACTOR: wsl} { devtools-guard fluxer $DEVTOOLS_PORT }) null "devtools-guard declares on wsl"

    let me = ^id -u | str trim | into int
    let owners = $dir | path join owners
    $"(^id -un | str trim)\nno-such-login-dot-test\n" | save $owners

    let rules = devtools-load $dir $owners
    assert equal (set-elements $rules ports) [$DEVTOOLS_PORT] "fw-devtools ports did not take devtools-guard's file"
    assert equal (set-elements $rules owner_uid) [$me] "fw-devtools owner_uid is not the owners' uids"

    # a proxy's backend port: guarded too, with one accept for the proxy's user ahead of the owners' reset
    let proxied = with-env {FORM_FACTOR: desktop} {
        devtools-guard proxied $PROXY_PORT --backend $BACKEND_PORT --backend-user root
    } | decls-flatten | get 0
    $proxied.content | save ($ports | path join proxied.nft)
    let with_backend = devtools-load $dir $owners
    let first = $with_backend | where { $in.rule? != null } | get 0.rule.expr | to json --raw
    assert equal (set-elements $with_backend ports | sort) ([$DEVTOOLS_PORT $PROXY_PORT $BACKEND_PORT] | sort) "backend ports"
    assert ($first =~ $'"right":($BACKEND_PORT)\b' and $first =~ '"right":0\b' and $first =~ '"accept"') $"backend accept: ($first)"
    rm ($ports | path join proxied.nft)

    # a module listening on a run of ports, like godot's visualizer, guards each of them
    let run = [($DEVTOOLS_PORT + 1) ($DEVTOOLS_PORT + 2)]
    (with-env {FORM_FACTOR: desktop} { devtools-guard run $run } | decls-flatten | get 0).content | save ($ports | path join run.nft)
    assert equal (set-elements (devtools-load $dir $owners) ports | sort) ([$DEVTOOLS_PORT ...$run] | sort) "a port list"
    rm ($ports | path join run.nft)

    "" | save --force $owners
    let fallback = set-elements (devtools-load $dir $owners) owner_uid
    assert ($me in $fallback and ($fallback | all { $in >= $LOGIN_UID_MIN })) $"fw-devtools without an owner: ($fallback | to nuon)"
    rm --force $owners
    assert ($me in (set-elements (devtools-load $dir $owners) owner_uid)) "fw-devtools without an owners file"

    if (which python3 | is-not-empty) {
        let ruleset = $dir | path join fw-devtools.nft
        # inside the namespace this process is uid 0
        assert (devtools-reaches $ruleset 0) "fw-devtools resets the owner"
        assert not (devtools-reaches $ruleset $FOREIGN_UID) "fw-devtools lets another uid onto the port"
    }

    rm --recursive --force $dir
}

# A datagram per port out of a foreign uplink under fw-egress, then how many left it. The namespace's one user is uid 0,
# put into timesync_uid or not; SETUP opens the portal window or leaves it shut.
const TIME_PROBE = 'set -e
ip link set lo up
ip link add d0 type dummy
ip link set d0 addrgenmode none
ip addr add @HOST@/24 dev d0
ip link set d0 up
ip neigh add @PEER@ lladdr 02:00:5e:10:00:01 dev d0
nft -f @RULES@
nft add element inet fw_egress timesync_uid "{ @UID@ }"
@SETUP@
nft "add table inet probe; add chain inet probe post { type filter hook postrouting priority 300; }"
nft add rule inet probe post oifname d0 counter
for port in @PORTS@; do bash -c "echo q > /dev/udp/@PEER@/$port" 2>/dev/null || true; done
nft -j list table inet probe'

def time-window [rules: path]: nothing -> nothing {
    let open_window = 'nft add element inet fw_egress portal "{ d0 timeout 60s }"'
    let cases = [
        [what setup uid ports sent];
        ["time sync in a window" $open_window 0 [123] 1]
        ["time sync without one" "true" 0 [123] 0]
        ["time sync after its end" $"($open_window); nft delete element inet fw_egress portal '{ d0 }'" 0 [123] 0]
        ["time sync after the timeout" 'nft add element inet fw_egress portal "{ d0 timeout 1s }"; sleep 1.5' 0 [123] 0]
        ["another user in a window" $open_window $FOREIGN_UID [123] 0]
        ["time sync's user on other ports" $open_window 0 [122 124 443 853] 0]
    ]
    assert ($cases | any { $in.sent > 0 }) "time-window: a probe that never sends proves nothing"
    assert ($FOREIGN_UID != 0) "time-window: another user is time sync's"

    for c in $cases {
        let script = $TIME_PROBE | text-render {
            HOST: $HOST_ADDRESS PEER: $PEER_ADDRESS RULES: $rules UID: $c.uid SETUP: $c.setup PORTS: ($c.ports | str join " ")
        }
        let r = ^unshare -rn bash -c $script | complete
        assert equal $r.exit_code 0 $"($c.what): the probe failed: ($r.stderr)"
        let sent = $r.stdout | from json | get nftables | where { $in.rule? != null } | get 0.rule.expr
            | where { $in.counter? != null } | get 0.counter.packets
        assert equal $sent $c.sent $"($c.what): ($sent) datagrams left"
    }
}

# Two datagrams out of LINK, one of them carrying MARK, then how many left it.
const TUNNEL_PROBE = 'set -e
ip link set lo up
ip link add @LINK@ type dummy
ip link set @LINK@ addrgenmode none
ip addr add @HOST@/24 dev @LINK@
ip link set @LINK@ up
ip neigh add @PEER@ lladdr 02:00:5e:10:00:01 dev @LINK@
nft -f @RULES@
nft "add table inet probe; add chain inet probe stamp { type filter hook output priority -10; }"
nft add rule inet probe stamp udp dport 51820 meta mark set @MARK@
nft "add chain inet probe post { type filter hook postrouting priority 300; }"
nft add rule inet probe post oifname @LINK@ counter
for port in 53 51820; do bash -c "echo q > /dev/udp/@PEER@/$port" 2>/dev/null || true; done
nft -j list chain inet probe post'

def tunnel-egress [rules: path]: nothing -> nothing {
    let cases = [
        [what link mark sent];
        ["inside eduvpn" $EDUVPN_IFACE 1 2]
        ["eduvpn's own packets on a foreign uplink" d0 51860 1]
        ["an unknown mark on a foreign uplink" d0 1 0]
    ]
    for c in $cases {
        let script = $TUNNEL_PROBE | text-render {
            LINK: $c.link HOST: $HOST_ADDRESS PEER: $PEER_ADDRESS RULES: $rules MARK: $c.mark
        }
        let r = ^unshare -rn bash -c $script | complete
        assert equal $r.exit_code 0 $"($c.what): the probe failed: ($r.stderr)"
        let sent = $r.stdout | from json | get nftables | where { $in.rule? != null } | get 0.rule.expr
            | where { $in.counter? != null } | get 0.counter.packets
        assert equal $sent $c.sent $"($c.what): ($sent) datagrams left"
    }
}

def main [] {
    if (which nft unshare | length) < 2 or (^unshare -rn true | complete).exit_code != 0 {
        print --stderr "nftables.test: skipped: needs nft and unprivileged user namespaces"
        return
    }

    let dir = mktemp --directory --tmpdir dot-nftables-test-XXXXXX
    let trusted_network = $dir | path join trusted-network
    "eth9\n" | save $trusted_network
    open --raw $RULESET | text-render {VPN_IFACE: $VPN_IFACE EDUVPN_IFACE: $EDUVPN_IFACE} | save ($dir | path join fw-egress.nft)
    let command = load-command $UNIT egress $dir $trusted_network
    let rules = load $command []

    for e in ($ESCAPES | transpose set user) {
        let uid = ^id -u $e.user | str trim | into int
        assert equal (set-elements $rules $e.set) [$uid] $"($e.set) is not ($e.user)'s uid ($uid)"
    }

    assert equal (set-elements $rules trusted_links) [eth9] "trusted_links did not take /run/trusted-network"

    time-window ($dir | path join fw-egress.nft)
    tunnel-egress ($dir | path join fw-egress.nft)

    # a fresh install: no tor user, the switch still loads and pacman still gets out
    let shim = $dir | path join bin
    mkdir $shim
    "#!/bin/sh\n[ \"$2\" = tor ] && exit 1\nexec /usr/bin/id \"$@\"\n" | save ($shim | path join id)
    ^chmod +x ($shim | path join id)
    let fresh = load $command [$shim]
    rm --recursive --force $dir

    assert (set-elements $fresh tor_uid | is-empty) "tor_uid filled without a tor user"
    assert (set-elements $fresh fetch_uid | is-not-empty) "no fetch_uid without a tor user"

    assert not (inbound-rules "" | str contains $PENTEST_IFACE) "fw-inbound opens tun0 without pentest_listeners"
    assert (inbound-rules $PENTEST_LINKS | str contains $PENTEST_IFACE) "fw-inbound leaves tun0 out with pentest_listeners"
    lockdown-default
    drop-swap
    inbound-knock
    devtools
    assert equal (devtools-port-args dotfiles-test-unguarded $DEVTOOLS_PORT) [] "a port without its guard file"
}
