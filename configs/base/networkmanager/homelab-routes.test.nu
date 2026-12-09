#!/usr/bin/env -S nu --no-config-file
# A home link routes the lab nets in table 178 via the lab router when it is on the lan, else via the link's gateway.

use std/assert

const HERE = path self .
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

# The dispatcher and its lib copied into dir with every MOVED path and /sys/class/net under dir.
def stage [dir: path]: nothing -> path {
    let root = $dir | path join root
    let sources = [homelab-routes.nu lib/dispatch.nu] | each {|f| {file: $f, text: (open --raw ($HERE | path join scripts $f))} }
    let staged = $MOVED | reduce --fold $sources {|p, acc|
        let quoted = $"\"($p)\""
        assert ($acc | any { $in.text | str contains $quoted }) $"($p) is no longer a path of the dispatcher"
        $acc | update text { str replace --all $quoted $"\"($root)($p)\"" }
    }
    let copy = $dir | path join dispatcher
    mkdir ($copy | path join lib)
    for f in $staged {
        $f.text | str replace --all "/sys/class/net/" $"($root)/sys/class/net/" | save ($copy | path join $f.file)
    }
    mkdir ($root | path join sys class net $IFACE device) ($root | path join run) ($root | path join etc NetworkManager)
    let bin = $dir | path join bin
    mkdir $bin
    for s in $STUBS {
        let body = match $s {
            ip => ([
                'case "$*" in'
                $"    \"-4 route show default dev ($IFACE)\"\) echo \"default via ($GATEWAY) dev ($IFACE) proto dhcp metric 100\";;"
                '    "-4 route get "*) printf "%s\n" "$ROUTE_GET";;'
                'esac'
            ] | str join "\n")
            _ => 'exit 0'
        }
        $"#!/bin/sh\necho \"($s) $*\" >> \"($dir)/calls\"\n($body)\n" | save ($bin | path join $s)
        chmod +x ($bin | path join $s)
    }
    $copy | path join homelab-routes.nu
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
    let calls = $dir | path join calls
    {calls: (if ($calls | path exists) { open --raw $calls | lines } else { [] }), stderr: $r.stderr}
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
    for c in $cases {
        let r = event $dir $script $c.home (lab-env $c.router) $c.route_get
        let routes = table-routes $r.calls
        let want = if $c.hop == null { [] } else {
            $NETS | each {|net| $"ip route replace ($net) via ($c.hop) dev ($IFACE) table ($TABLE)" }
        }
        assert equal $routes $want $"($c.what): table ($TABLE) got ($routes | to nuon)"
        let warned = $r.stderr | str contains "is not on"
        assert equal $warned $c.warned $"($c.what): fallback warning ($warned), stderr ($r.stderr)"
    }
    rm --recursive --force $dir
}
