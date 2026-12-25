#!/usr/bin/nu --no-config-file
# the tunnel's udp socket stays in the main namespace with wg-quick's fwmark, which fw-egress lets out

use std/assert

const NS = "protonvpn"
const IFACE = "wg-protonvpn"
const CONF = "/etc/wireguard/protonvpn-netns.conf"
const FWMARK = "51820"
const MTU_DEFAULT = "1420"
# ipv4's smallest and largest
const MTU_RANGE = 576..65535
# IFNAMSIZ without its closing zero
const IFACE_LENGTH_MAX = 15

def "main down" []: nothing -> nothing {
    assert ($CONF | str contains $"/($NS)") $"netns: ($CONF) is not ($NS)'s"
    assert ($IFACE != "wg0") "netns: the home tunnel's interface"
    do { ^ip netns del $NS } | complete | ignore
    do { ^ip link del $IFACE } | complete | ignore
}

def "main up" []: nothing -> nothing {
    # all read before the old namespace goes, so a config that cannot come up leaves it standing
    let conf = open --raw $CONF | lines
    let addresses = $conf | parse --regex '^\s*Address\s*=(?<v>.*)$' | get v | split row "," | str trim | where $it != ""
    if ($addresses | is-empty) { error make {msg: $"netns: ($CONF) has no Address"} }
    let mtu = $conf | parse --regex '^\s*MTU\s*=\s*(?<v>\d+)\s*$' | get --optional 0.v | default $MTU_DEFAULT
    if ($mtu | into int) not-in $MTU_RANGE { error make {msg: $"netns: ($CONF) sets an MTU of ($mtu)"} }
    assert (($IFACE | str length) <= $IFACE_LENGTH_MAX) $"netns: ($IFACE) is too long for an interface"
    # wg reads 0 as no mark, and fw-egress then drops the tunnel's own packets
    assert (($FWMARK | into int) > 0) "netns: the tunnel's packets would go out unmarked"

    main down

    ^ip netns add $NS
    ^ip -n $NS link set lo up
    ^ip link add $IFACE type wireguard
    ^wg-quick strip $CONF | ^wg setconf $IFACE /dev/stdin
    ^wg set $IFACE fwmark $FWMARK
    ^ip link set $IFACE netns $NS

    for address in $addresses { ^ip -n $NS addr add $address dev $IFACE }

    ^ip -n $NS link set $IFACE mtu $mtu up
    ^ip -n $NS route add default dev $IFACE

    if ($addresses | any { $in | str contains ":" }) {
        ^ip -n $NS -6 route add default dev $IFACE
    } else {
        ^ip netns exec $NS sysctl -qw net.ipv6.conf.all.disable_ipv6=1
    }
}

def main []: nothing -> nothing {
    print --stderr "usage: netns up|down"
    exit 2
}
