#!/usr/bin/env -S nu --no-config-file
# The units each event starts and stops per untrusted_policy and trust; a missing or unknown policy is lockdown-tor.

use std/assert
use test/dispatcher.nu [dispatcher-stage dispatcher-calls]

const LIB = path self ../../../scripts/lib
const IFACE = "eth9"
const STUBS = [systemctl sysctl nmcli resolvectl ip nft systemd-run]
# the dispatcher's own paths, each moved under the scratch dir; one gone from the source fails the test
const MOVED = [
    /run/home-network /run/trusted-network /run/persona-lockdown /run/persona-tor /usr/local/bin/tor-router
    /usr/bin/tor /etc/NetworkManager/vm-guest /etc/NetworkManager/untrusted-policy
    /etc/systemd/system/dotfiles-stage.service /etc/NetworkManager/portal-seconds /etc/NetworkManager/homelab.env
]
const LOCKDOWN = [fw-egress.service fw-lockdown.service tor-router.service]
# the link's dhcp search domains as resolvectl prints them, which a portal window saves for its end
const DOMAINS = [lab.example "~."]
const PORTAL_DOMAINS_ENV = "PERSONA_PORTAL_DOMAINS"

# systemctl is-active and ip link show find nothing up; nmcli has the one link connected
def stage [dir: path]: nothing -> path {
    let domains = $"Link 2 \(($IFACE)\): ($DOMAINS | str join ' ')"
    let bodies = {
        systemctl: 'case "$1" in is-active|list-units) exit 3;; esac'
        ip: 'exit 1'
        nmcli: $'[ "$1" = -t ] && echo "ethernet:connected:($IFACE)"; exit 0'
        resolvectl: $'[ "$1" = dns ] && [ "$2" = wg0 ] && echo "Link 9: 192.0.2.1"; [ "$1" = domain ] && [ $# = 2 ] && echo "($domains)"; exit 0'
    }

    let stubs = $STUBS | each {|s| {$s: ($bodies | get --optional $s | default 'exit 0')} } | into record
    let script = dispatcher-stage $dir persona-dispatcher.nu $IFACE $MOVED $stubs

    let root = $dir | path join root
    mkdir ($root | path join usr bin) ($root | path join usr local bin)
    touch ($root | path join usr bin tor) ($root | path join usr local bin tor-router)

    $script
}

# The calls one event made (an `up` of IFACE unless args say otherwise), from a lockdown marker as at boot.
def event [dir: path, script: path, policy: any, trusted: bool, args: list<string> = [], extra_env: record = {}]: nothing -> list<string> {
    let root = $dir | path join root

    rm --force ($dir | path join calls) ($root | path join run persona-tor) ($root | path join etc NetworkManager untrusted-policy)
    touch ($root | path join run persona-lockdown)
    if $policy != null { $"($policy)\n" | save --force ($root | path join etc NetworkManager untrusted-policy) }
    (if $trusted { $"($IFACE)\n" } else { "" }) | save --force ($root | path join run trusted-network)

    let r = with-env ({PATH: ([($dir | path join bin)] ++ $env.PATH), CONNECTION_UUID: "test-uuid"} | merge $extra_env) {
        ^nu --no-config-file -I $LIB $script ...(if ($args | is-empty) { [$IFACE up] } else { $args }) | complete
    }

    assert equal $r.exit_code 0 $"dispatcher failed \(policy ($policy), trusted ($trusted)\): ($r.stderr)"
    dispatcher-calls $dir
}

# The units a verb named, flags dropped, sorted.
def units [calls: list<string>, verb: string]: nothing -> list<string> {
    $calls | where ($it | str starts-with $"systemctl ($verb) ") | each { split row " " | skip 2 } | flatten
    | where not ($it | str starts-with "-") | sort
}

def main [] {
    let dir = mktemp --directory --tmpdir dot-persona-test-XXXXXX
    let script = stage $dir

    let cases = [
        [what policy trusted started stopped];
        ["no policy file, foreign" null false $LOCKDOWN [avahi-daemon.socket]]
        ["an unknown policy, foreign" bogus false $LOCKDOWN [avahi-daemon.socket]]
        ["lockdown-tor, foreign" lockdown-tor false $LOCKDOWN [avahi-daemon.socket]]
        ["lockdown-tor, trusted" lockdown-tor true [avahi-daemon.socket fw-egress.service fw-inbound.service] []]
        ["no policy file, trusted" null true [avahi-daemon.socket fw-egress.service fw-inbound.service] []]
        ["firewall-only, foreign" firewall-only false [fw-lockdown.service] [avahi-daemon.socket fw-egress.service]]
        ["firewall-only, trusted" firewall-only true [avahi-daemon.socket fw-inbound.service] [fw-egress.service]]
        ["off, foreign" off false [avahi-daemon.socket fw-inbound.service] [fw-egress.service]]
    ]

    for c in $cases {
        let calls = event $dir $script $c.policy $c.trusted
        let started = units $calls start

        # the nas mount follows home, which no case is: every up away stops it
        assert ("mnt-homelab.mount" in (units $calls stop)) $"($c.what): an up away left the nas mounted"
        assert ("mnt-labtokens.mount" in (units $calls stop)) $"($c.what): an up away left the token share mounted"

        let stopped = units $calls stop | where $it not-in [mnt-homelab.mount mnt-labtokens.mount]

        assert equal $started ($c.started | sort) $"($c.what): started ($started | to nuon), wants ($c.started | to nuon)"
        assert equal $stopped ($c.stopped | sort) $"($c.what): stopped ($stopped | to nuon), wants ($c.stopped | to nuon)"

        let v6 = $calls | where ($it | str contains $"net.ipv6.conf.($IFACE).disable_ipv6=") | get --optional 0
        let v6_off = ($v6 | default "" | str ends-with "=1")
        let wants_off = not $c.trusted and $c.policy not-in [firewall-only off]

        assert equal $v6_off $wants_off $"($c.what): ipv6 on the link ($v6)"
    }

    # the foreign link's down (its node gone) lifts the lockdown, and with it ipv6 off on the trusted link left
    let calls = event $dir $script lockdown-tor true [eth8 down]
    assert ($"sysctl -wq net.ipv6.conf.($IFACE).disable_ipv6=0" in $calls) (
        $"lockdown lifted by a down: ipv6 stays off on ($IFACE): ($calls | to nuon)"
    )

    # a down at home (sleep, a carrier blip) has no route to unmount over; the next up decides
    assert ("mnt-homelab.mount" not-in (units $calls stop)) $"a down stopped the nas mount: ($calls | to nuon)"
    assert ("mnt-labtokens.mount" not-in (units $calls stop)) $"a down stopped the token share: ($calls | to nuon)"

    # off trusts every network: a portal's end gives the link back its resolver as on any up
    let calls = event $dir $script off false [$IFACE portal-end]
    let foreign = $"resolvectl default-route ($IFACE) no" in $calls
    assert (not $foreign and $"resolvectl dnsovertls ($IFACE) opportunistic" in $calls) (
        $"off, portal end: foreign dns on ($IFACE): ($calls | to nuon)"
    )

    # a portal window hands its end the link's domains through the environment, never argv
    let calls = event $dir $script lockdown-tor false [$IFACE portal]
    let scheduled = $calls | where ($it | str starts-with "systemd-run ") | get --optional 0 | default ""
    let saved = $scheduled | parse --regex ('--setenv ' + $PORTAL_DOMAINS_ENV + '=(?<json>\S+) ') | get --optional 0.json
    assert equal ($saved | default "null" | from json) $DOMAINS $"portal: saved domains in ($scheduled)"
    assert ($scheduled | str ends-with $" ($IFACE) portal-end") $"portal: domain words after portal-end: ($scheduled)"

    # the network became trusted during the window: its end gives the link its saved domains back
    let calls = event $dir $script lockdown-tor true [$IFACE portal-end] {$PORTAL_DOMAINS_ENV: $saved}
    assert ($"resolvectl domain ($IFACE) ($DOMAINS | str join ' ')" in $calls) $"trusted portal end: ($calls | to nuon)"

    # dot on every trusted network but the home link, whose only resolver is the lab's, which serves none
    let root = $dir | path join root
    "HOMELAB_DNS=192.0.2.53\n" | save --force ($root | path join etc NetworkManager homelab.env)

    let calls = event $dir $script lockdown-tor true
    assert ($"resolvectl dnsovertls ($IFACE) opportunistic" in $calls) $"trusted, not home: ($calls | to nuon)"

    $"($IFACE)\n" | save --force ($root | path join run home-network)
    let calls = event $dir $script lockdown-tor true
    assert ($"resolvectl dnsovertls ($IFACE) no" in $calls) $"home with a lab resolver: dot probed ($calls | to nuon)"

    let calls = event $dir $script off false [$IFACE portal-end]
    assert ($"resolvectl dnsovertls ($IFACE) no" in $calls) $"home, portal end: dot probed ($calls | to nuon)"

    # wg0 asks the lab for the lab's names alone, in the clear; without a domain it keeps wg-quick's settings
    let calls = event $dir $script lockdown-tor false [wg0 up]
    assert not ($calls | any { $in starts-with "resolvectl domain wg0" }) $"wg0 without a lab domain: ($calls | to nuon)"
    "HOMELAB_DNS=192.0.2.53\nHOMELAB_DOMAIN=lab.example\n" | save --force ($root | path join etc NetworkManager homelab.env)
    let calls = event $dir $script lockdown-tor false [wg0 up]
    # the house's address of the resolver is out of the tunnel's reach
    assert not ($calls | any { $in starts-with "resolvectl dns wg0 " }) $"wg0 up: its resolver replaced: ($calls | to nuon)"
    for want in ["domain wg0 ~lab.example" "default-route wg0 no" "dnsovertls wg0 no" "dnssec wg0 no"] {
        assert ($"resolvectl ($want)" in $calls) $"wg0 up: no resolvectl ($want): ($calls | to nuon)"
    }

    rm ($root | path join etc NetworkManager homelab.env)
    let calls = event $dir $script lockdown-tor true
    assert ($"resolvectl dnsovertls ($IFACE) opportunistic" in $calls) $"home without a lab: ($calls | to nuon)"

    rm --recursive --force $dir
}
