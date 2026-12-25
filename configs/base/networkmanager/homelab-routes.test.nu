#!/usr/bin/env -S nu --no-config-file
# A home link routes the lab nets in table 178 via the lab router when it is on the lan, else via the link's gateway.

use std/assert
use test/dispatcher.nu [dispatcher-stage dispatcher-calls]

const LIB = path self ../../../scripts/lib
const IFACE = "eth9"
const TABLE = "178"
const GATEWAY = "192.0.2.1"
const ROUTER = "192.0.2.29"
const ROUTER_OFF_LAN = "198.51.100.29"
const NETS = ["10.0.0.0/24" "10.100.0.0/24"]
const STUBS = [ip nmcli resolvectl busctl systemd-run]
# the dispatcher's own paths, each moved under the scratch dir; one gone from the source fails the test
const MOVED = [
    /run/home-network /etc/NetworkManager/homelab.env /etc/NetworkManager/NetworkManager.conf
    /usr/local/bin/mirrorlist-update /etc/pacman.d/homelab-mirror
]

# ip answers the default route and, from ROUTE_GET, the route to the lab router; the rest only log.
def stage [dir: path]: nothing -> path {
    assert ($GATEWAY not-in [$ROUTER $ROUTER_OFF_LAN]) "the gateway is the router, no case tells the two apart"
    assert equal ($STUBS | uniq) $STUBS "a program stubbed twice"
    let ip = [
        'case "$*" in'
        $"    \"-4 route show default dev ($IFACE)\"\) echo \"default via ($GATEWAY) dev ($IFACE) proto dhcp metric 100\";;"
        '    "-4 route get "*) printf "%s\n" "$ROUTE_GET";;'
        'esac'
    ] | str join "\n"

    let stubs = $STUBS | each {|s| {$s: (if $s == ip { $ip } else { 'exit 0' })} } | into record

    dispatcher-stage $dir homelab-routes.nu $IFACE $MOVED $stubs
}

# The calls and stderr of one up of IFACE, at home or not, with lab.env as the env file and route_get as ip's answer.
def event [dir: path, script: path, home: bool, lab: string, route_get: string]: nothing -> record {
    let root = $dir | path join root
    rm --force ($dir | path join calls)
    $lab | save --force ($root | path join etc NetworkManager homelab.env)
    (if $home { $"($IFACE)\n" } else { "" }) | save --force ($root | path join run home-network)

    let r = with-env {PATH: ([($dir | path join bin)] ++ $env.PATH), ROUTE_GET: $route_get} {
        ^nu --no-config-file -I $LIB $script $IFACE up | complete
    }

    assert equal $r.exit_code 0 $"dispatcher failed: ($r.stderr)"

    let calls = dispatcher-calls $dir
    assert ($calls | is-not-empty) "the dispatcher called no stub: it ran the real programs or nothing"
    assert ($calls | all { ($in | split row " " | first) in $STUBS }) "a call of a program that is no stub"
    {calls: $calls, stderr: $r.stderr}
}

def lab-env [router: string]: nothing -> string {
    let line = if $router == "" { "" } else { $"HOMELAB_ROUTER=($router)\n" }
    $"HOMELAB_DNS=($ROUTER)\n($line)HOMELAB_DOMAIN=example.test\nHOMELAB_NETS=\"($NETS | str join ' ')\"\n"
}

def table-routes [calls: list<string>]: nothing -> list<string> {
    $calls | where ($it | str starts-with "ip route replace") and ($it | str ends-with $"table ($TABLE)")
}

def main [] {
    let dir = mktemp --directory --tmpdir dot-homelab-routes-test-XXXXXX
    let script = stage $dir
    let on_lan = $"($ROUTER) dev ($IFACE) src 192.0.2.50 uid 0"
    let off_lan = $"($ROUTER_OFF_LAN) via ($GATEWAY) dev ($IFACE) src 192.0.2.50 uid 0"

    let cases = [
        [what home router route_get hop warned];
        ["home, router on the lan" true $ROUTER $on_lan $ROUTER false]
        ["home, router off the lan" true $ROUTER_OFF_LAN $off_lan $GATEWAY true]
        ["home, env without a router" true "" "" $GATEWAY true]
        ["away" false $ROUTER $on_lan null false]
    ]

    assert ($cases | any { not $in.home }) "no case away from home"
    assert equal ($cases.what | uniq) $cases.what "two cases share a name"

    for c in $cases {
        let r = event $dir $script $c.home (lab-env $c.router) $c.route_get
        let routes = table-routes $r.calls

        let want = if $c.hop == null { [] } else {
            $NETS | each {|net| $"ip route replace ($net) via ($c.hop) dev ($IFACE) table ($TABLE)" }
        }

        let rules = $r.calls | where { str starts-with "ip rule add" } | length
        assert equal $rules ($want | length) $"($c.what): ($rules) rules for ($want | length) routes"
        assert equal $routes $want $"($c.what): table ($TABLE) got ($routes | to nuon)"

        let warned = $r.stderr | str contains "is not on"
        assert equal $warned $c.warned $"($c.what): fallback warning ($warned), stderr ($r.stderr)"
    }

    rm --recursive --force $dir
}
