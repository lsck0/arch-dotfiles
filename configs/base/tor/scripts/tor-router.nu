#!/usr/bin/env -S nu --no-config-file -I /var/lib/dotfiles/repo/scripts/lib
# its own table, so portmaster's, docker's and fail2ban's rules stay untouched and stop is one table delete

use std/assert
use network.nu [HOME_NETWORK TRUSTED_NETWORK WG_IFACE lab-env lab-nets]
use state.nu [file-lines text-render unit-active]

const TABLE = "tor_router"
const TRANS_PORT = 9040
const DNS_PORT = 6669
# proton, wg-quick, eduvpn (51860, the default in its nm.py)
const TUNNEL_MARKS = "0x0ea13b2c, 0x0000ca6c, 0x0000ca94"
# proton's local agent (LOCAL_AGENT_SERVER_ADDR in its client), asked through the tunnel before a connect counts as up
const PROTON_AGENT = "10.2.0.1"
const PROTON_AGENT_PORT = 65432
# base/ssh's router and desktop: a full tunnel routes the house lan through table 51820, so the main table lacks them
const WG_HOSTS = "@WG_HOSTS@"
const RULESET = r#'add table inet @TABLE@
delete table inet @TABLE@
table inet @TABLE@ {
	# lan direct only out a trusted link, homelab only out a home one or wg0; a foreign same-subnet lan goes via tor
	set trusted_links { type ifname; }
	set lan4 { type ipv4_addr; flags interval; auto-merge; }
	# homelab subnets and dns, house hosts, wg0's routed prefixes; never a full tunnel's default
	set wg4 { type ipv4_addr; flags interval; auto-merge; }
	set lab_dns { type ipv4_addr; @LAB_DNS@ }
	# 127.192.0.0/10 is torrc's VirtualAddrNetworkIPv4 and must reach the TransPort
	set direct4 { type ipv4_addr; flags interval; elements = { 127.0.0.0/9, 127.128.0.0/10 } }
	set direct6 { type ipv6_addr; flags interval; elements = { fe80::/10, ::1/128 } }

	# before portmaster's dns redirect at dstnat, so lookups reach tor's DNSPort
	chain nat_output {
		type nat hook output priority dstnat - 10; policy accept;
		meta skuid @TOR_UID@ return
		# a vpn's handshake goes out as itself, so the persona dispatcher's tor can hand over to protonvpn
		meta l4proto udp meta mark { @TUNNEL_MARKS@ } return
		oifname "proton0" ip daddr @PROTON_AGENT@ tcp dport @PROTON_AGENT_PORT@ return
		# the dhcp client's unicast renew and broadcast rebind; redirected, the lease runs out
		udp sport 68 udp dport 67 return
		# the homelab's split-horizon dns stays plain out a home link or wg0, before the redirect below
		oifname @trusted_links ip daddr @lab_dns meta l4proto { tcp, udp } th dport 53 return
		oifname "wg0" ip daddr @wg4 return
		udp dport 53 redirect to :@DNS_PORT@
		tcp dport 53 redirect to :@TRANS_PORT@
		# no lo: the automapped 127.192.0.0/10 must still reach the TransPort
		oifname { "virbr*", "docker*", "br-*", "veth*", "waydroid*", "lxc*" } return
		oifname @trusted_links ip daddr @lan4 return
		ip daddr @direct4 return
		ip6 daddr @direct6 return
		meta l4proto { tcp, udp } redirect to :@TRANS_PORT@
	}

	chain filter_output {
		type filter hook output priority filter; policy accept;
		ct direction reply accept
		oifname { "lo", "virbr*", "docker*", "br-*", "veth*", "waydroid*", "lxc*" } accept
		oifname @trusted_links ip daddr @lan4 accept
		oifname "wg0" ip daddr @wg4 accept
		ip daddr 127.0.0.0/8 accept
		ip6 daddr @direct6 accept
		meta skuid @TOR_UID@ accept
		meta l4proto udp meta mark { @TUNNEL_MARKS@ } accept
		oifname "proton0" ip daddr @PROTON_AGENT@ tcp dport @PROTON_AGENT_PORT@ accept
		udp sport 68 udp dport 67 accept
		icmpv6 type { nd-neighbor-solicit, nd-neighbor-advert } accept
		# connections opened before start fail fast instead of continuing in the clear
		meta l4proto tcp reject with tcp reset
		# icmp and other protocols cannot leak
		reject
	}

	# guests cannot reach the TransPort, so their forwarding is blocked; no wg*, so they cannot leave through a tunnel
	chain filter_forward {
		type filter hook forward priority filter - 1; policy accept;
		ct direction reply accept
		oifname { "docker*", "br-*", "veth*", "virbr*", "waydroid*", "lxc*" } accept
		reject
	}
}
'#

def homelab []: nothing -> record {
    let lab = lab-env
    {dns: ($lab.HOMELAB_DNS? | default ""), nets: (lab-nets $lab)}
}

# The prefixes the main table routes out link, never a full tunnel's default or its two /1 halves.
def routes [link: string, ...filter: string]: nothing -> list<string> {
    # without one the whole main table, default included, would count as the lan
    assert ($link != "") "routes: no link"
    ^ip -4 route show dev $link ...$filter | complete | get stdout | lines | each { split row " " | first }
    | where $it != default and not ($it =~ '/[01]$')
}

# Refills the lan bypass for the trusted links and wg0; flushed first, so a failed fill only keeps the lan on tor.
def home-fill []: nothing -> nothing {
    let ifaces = file-lines $TRUSTED_NETWORK
    let lab = homelab
    let home_lab = if (file-lines $HOME_NETWORK | is-empty) { [] } else { $lab.nets }

    let sets = {
        trusted_links: $ifaces
        lan4: ($home_lab ++ ($ifaces | each { routes $in scope link proto kernel } | flatten))
        wg4: ($lab.nets ++ [$lab.dns] ++ ($WG_HOSTS | split row " ") ++ (routes $WG_IFACE))
    }

    assert ($WG_HOSTS !~ '@') "home-fill: this copy was never rendered, wg0's hosts are a placeholder"
    assert ($sets | columns | all {|set| $RULESET | str contains $"set ($set) {" }) "home-fill: a set the table does not have"
    let direct = $sets.lan4 ++ $sets.wg4
    # routes drops these, so one here is the lab's or an option's, and it is the way around tor for everything
    let wide = $direct | where $it =~ '^default$|/[01]$'
    if ($wide | is-not-empty) { error make {msg: $"tor-router: a direct route for the internet: ($wide | str join ' ')"} }
    assert ($WG_IFACE != "") "home-fill: no tunnel named, every route would count as its own"
    assert ($sets | values | flatten | all { $in !~ '[,{}]' }) "home-fill: an element holds nft syntax of its own"

    # nothing below may stop between a flush and its fill for longer than nft takes
    $sets | items {|set, elements|
        ^nft flush set inet $TABLE $set

        let unique = $elements | where $it != "" | uniq | sort
        if ($unique | is-not-empty) { ^nft add element inet $TABLE $set $"{ ($unique | str join ',') }" }
    } | ignore
}

def "main start" []: nothing -> nothing {
    if not (unit-active tor.service) {
        print --stderr "tor-router: tor.service is not active, start it first"
        exit 1
    }

    assert ($RULESET | str contains "TOR_UID") "tor-router: no rule lets tor itself out"
    let dns = (homelab).dns
    if $dns !~ '^[0-9.]*$' { error make {msg: $"tor-router: the lab's dns ($dns) is no address"} }
    let uid = ^id -u tor | str trim
    # its rule lets that user out in the clear
    assert ($uid =~ '^\d+$') $"tor-router: tor's uid is ($uid | to nuon)"
    assert ($uid != "0") "tor-router: tor is root, everything root sends would bypass it"
    assert ($TRANS_PORT != $DNS_PORT) "tor-router: lookups and connections share a port of tor"
    assert ($TUNNEL_MARKS | split row ", " | all { $in =~ '^0x[0-9a-f]{8}$' and $in != "0x00000000" }) "tor-router: a mark every unmarked packet has"

    let rules = $RULESET | text-render {
        TABLE: $TABLE TRANS_PORT: $TRANS_PORT DNS_PORT: $DNS_PORT TUNNEL_MARKS: $TUNNEL_MARKS
        PROTON_AGENT: $PROTON_AGENT PROTON_AGENT_PORT: $PROTON_AGENT_PORT
        TOR_UID: $uid LAB_DNS: (if $dns == "" { "" } else { $"elements = { ($dns) }" })
    }
    assert ($rules !~ '@[A-Z_]+@') "tor-router: a placeholder left in the ruleset"
    assert ($rules | str contains $"meta l4proto { tcp, udp } redirect to :($TRANS_PORT)\n") "tor-router: the ruleset sends nothing into tor"
    # one transaction: the old table stands until the new one does
    assert ($rules | str starts-with $"add table inet ($TABLE)\ndelete table inet ($TABLE)\n") "tor-router: a start would add to the last table"
    $rules | ^nft -f -

    try { home-fill } catch { print --stderr "tor-router: trusted links not filled in, the lan goes through tor" }
}

# Also on wg0 up and down (the persona dispatcher): its routes change.
def "main home" []: nothing -> nothing {
    if (^nft list table inet $TABLE | complete).exit_code != 0 { return }
    home-fill
}

def "main stop" []: nothing -> nothing {
    assert ($TABLE not-in [fw fw_egress fw_devtools]) $"tor-router: ($TABLE) is the firewall's own table"
    ^nft destroy table inet $TABLE
}

def "main restart" []: nothing -> nothing {
    # start swaps the table in one transaction: a stop first would let traffic out in the clear, for good if start fails
    main start
}

# Transparent tor routing: start, stop, restart, or home (refill the lan bypass for the current trusted links).
def main []: nothing -> nothing {
    print --stderr "usage: tor-router {start|stop|restart|home}"
    exit 2
}
