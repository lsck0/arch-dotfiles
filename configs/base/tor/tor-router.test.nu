#!/usr/bin/env -S nu --no-config-file
# Under the kill switch, a lookup and a connection land on tor's DNSPort and TransPort, nothing leaves by the uplink.

const HERE = path self .
const ROUTER = $HERE | path join scripts tor-router.nu
const EGRESS = $HERE | path join .. nftables config fw-egress.nft
const UPLINK = "d0"
const UPLINK_ADDRESS = "10.9.9.2/24"
const UPLINK_GATEWAY = "10.9.9.1"
const VPN_ADDRESS = "10.2.0.2/32"
const REMOTE = "9.9.9.9"
const SEND_TIMEOUT = "2"

use std/assert
use ../../../scripts/lib/state.nu [text-render]
use ../networkmanager/scripts/lib/dispatch.nu [EDUVPN_IFACE VPN_IFACE]

def router-consts []: nothing -> record {
    let consts = open --raw $ROUTER | parse --regex '(?m)^const (?<k>[A-Z_]+) = "?(?<v>[^"\n]*)"?$' | transpose --header-row --as-record
    let read = [TABLE TRANS_PORT DNS_PORT TUNNEL_MARKS PROTON_AGENT PROTON_AGENT_PORT]
    assert ($read | all { $in in $consts }) $"tor-router.nu's constants read as ($consts | columns | str join ' ')"
    $consts
}

# tor-router.nu's RULESET with its own constants filled in; tor is a uid other than the test's, no homelab
def ruleset []: nothing -> string {
    let text = open --raw $ROUTER | parse --regex "(?s)const RULESET = r#'(?<r>.*?)'#" | get 0.r
        | text-render (router-consts | merge {TOR_UID: ((^id -u | into int) + 1) LAB_DNS: ""})
    assert ($text !~ '@[A-Z_]+@') "the ruleset keeps a placeholder"
    $text
}

# One tcp connect per port, two of them to proton's agent, and one udp datagram out, then the packets lo received and
# those the uplink and the vpn sent.
const PROBE = 'set -e
ip link set lo up
ip link add @UPLINK@ type dummy
# no link-local address: its router solicitation, let out by fw-egress, would count as a leak
ip link set @UPLINK@ addrgenmode none
ip addr add @ADDRESS@ dev @UPLINK@
ip link set @UPLINK@ up
ip route add default via @GATEWAY@
ip link add @VPN@ type dummy
ip addr add @VPN_ADDRESS@ dev @VPN@
ip link set @VPN@ up
ip route add @AGENT@ dev @VPN@
nft -f @EGRESS@
nft -f @RULES@
nft -f - <<EOF
table inet probe {
	chain input { type filter hook input priority -300; iifname "lo" meta l4proto { tcp, udp } th dport { @TRANS@, @DNS@ } counter; }
	chain post { type filter hook postrouting priority 300; oifname "@UPLINK@" counter; }
	chain agent { type filter hook postrouting priority 300; oifname "@VPN@" ip daddr @AGENT@ tcp dport @AGENT_PORT@ counter; }
	chain vpn { type filter hook postrouting priority 300; oifname "@VPN@" tcp dport != @AGENT_PORT@ counter; }
}
EOF
set +e
for p in @AGENT_PORT@ 443; do timeout @T@ bash -c "echo > /dev/tcp/@AGENT@/$p" 2>/dev/null; done
for p in 443 853 53; do timeout @T@ bash -c "echo > /dev/tcp/@REMOTE@/$p" 2>/dev/null; done
timeout @T@ bash -c "echo q > /dev/udp/@REMOTE@/53" 2>/dev/null
nft -j list table inet probe'

def probe [egress: path, rules: path]: nothing -> record {
    let consts = router-consts

    let script = $PROBE | text-render {
        UPLINK: $UPLINK ADDRESS: $UPLINK_ADDRESS GATEWAY: $UPLINK_GATEWAY EGRESS: $egress RULES: $rules
        TRANS: $consts.TRANS_PORT DNS: $consts.DNS_PORT REMOTE: $REMOTE T: $SEND_TIMEOUT
        VPN: $VPN_IFACE VPN_ADDRESS: $VPN_ADDRESS AGENT: $consts.PROTON_AGENT AGENT_PORT: $consts.PROTON_AGENT_PORT
    }

    let r = ^unshare -rn bash -c $script | complete
    assert ($r.exit_code == 0) $"probe failed: ($r.stderr)"

    let rules = $r.stdout | from json | get nftables | where { $in.rule? != null } | get rule
    let count = {|chain| $rules | where chain == $chain | get 0.expr | where { $in.counter? != null } | get 0.counter.packets }

    {loopback: (do $count input), uplink: (do $count post), agent: (do $count agent), vpn: (do $count vpn)}
}

def main [] {
    let tools = [nft unshare bash timeout ip]
    if (which ...$tools | length) < ($tools | length) or (^unshare -rn ip link add t0 type dummy | complete).exit_code != 0 {
        print --stderr "tor-router.test: skipped: needs nft, iproute2 and unprivileged network namespaces"
        return
    }

    let dir = mktemp --directory --tmpdir dot-tor-router-test-XXXXXX
    let rules = $dir | path join tor-router.nft
    let text = ruleset

    # the wg0 resolver (the router's tunnel address, the lab dns) keeps its split-horizon answers away from home
    let line = {|rule| $text | lines | enumerate | where ($it.item | str trim) == $rule | get 0.index }
    let wg_return = do $line 'oifname "wg0" ip daddr @wg4 return'
    let dns_redirect = do $line $"udp dport 53 redirect to :((router-consts).DNS_PORT)"
    let trusted_dns = do $line 'oifname @trusted_links ip daddr @lab_dns meta l4proto { tcp, udp } th dport 53 return'
    assert ($trusted_dns < $dns_redirect) "the lab's dns out a home link goes into tor"
    assert ($wg_return < $dns_redirect) "wg0 dns goes into tor"

    $text | save $rules

    let egress = $dir | path join fw-egress.nft
    open --raw $EGRESS | text-render {VPN_IFACE: $VPN_IFACE EDUVPN_IFACE: $EDUVPN_IFACE} | save $egress

    let r = probe $egress $rules

    # tor not up: no router table, so the kill switch alone stands and still lets nothing out
    let bare = $dir | path join none.nft
    "" | save $bare
    let alone = probe $egress $bare

    rm --recursive --force $dir
    assert equal $alone.uplink 0 "packets left by the uplink with fw-egress alone"

    # redirected, the agent's handshake ends in tor and no proton connect under the router succeeds
    assert ($r.agent >= 1) "proton's local agent is out of reach while tor-router is up"
    assert equal $r.vpn 0 "more than the local agent's port left by proton0 around tor"

    # four tcp syns (443 twice, dot on 853, dns over tcp) and one udp lookup, each redirected into tor
    assert ($r.loopback >= 5) $"($r.loopback) of 5 redirected packets reached tor's ports past fw-egress"
    assert equal $r.uplink 0 "packets left by the uplink around tor"
}
