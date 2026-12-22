#!/usr/bin/env -S nu --no-config-file -I /var/lib/dotfiles/repo/scripts/lib
# NM dispatcher: trust by hardware mac plus a known gateway, never the ssid, which a foreign network can copy.

use lib/dispatch.nu [HOME_NETWORK TOR_ROUTER TRUSTED_NETWORK file-lines link-physical ok out route-gateway untrusted-policy save-atomic]

const GATEWAYS = "/etc/NetworkManager/home-gateways"
const TRUSTED_GATEWAYS = "/etc/NetworkManager/trusted-gateways"
const TABLES = [fw_egress fw portmaster_bypass]
const NO_MAC = "00:00:00:00:00:00"
export const TIER_HOME = "home"
export const TIER_TRUSTED = "trusted"
export const TIER_NONE = "untrusted"
# /sys/class/net/<link>/addr_assign_type of a mac the device itself carries
const ASSIGN_PERMANENT = "0"

# home-gateways' lines; a malformed one is skipped, a mac alone has no gateway and no dhcp_server.
export def gateways-parse [lines: list<string>]: nothing -> table<mac: string, gateway: any, dhcp_server: any> {
    $lines | str trim | where $it != "" and not ($it | str starts-with "#") | each {|l|
        let f = $l | str lowercase | split row --regex '\s+'
        match ($f | length) {
            1 => {mac: $f.0, gateway: null, dhcp_server: null}
            3 => {mac: $f.0, gateway: $f.1, dhcp_server: $f.2}
            _ => null
        }
    } | compact
}

# `nmcli -t -f DHCP4.OPTION device show <link>`'s server identifier, null without a lease.
export def dhcp-server [options: string]: nothing -> any {
    $options | parse --regex '(?m):dhcp_server_identifier = (?<id>\S+)$' | get --optional 0.id
}

# Home needs all three fields of a line (a known mac cannot be rotated); a mac a full line names is not even trusted.
export def link-tier [home: table, trusted: list<string>, seen: any, --trust-all]: nothing -> string {
    if $seen == null { return $TIER_NONE }

    let named = $home | where mac == $seen.mac
    let full = $named | where gateway != null
    if ($full | any {|l| $l.gateway == $seen.gateway and $l.dhcp_server == $seen.dhcp_server }) { return $TIER_HOME }
    let vouched = $seen.mac in $trusted or (($full | is-empty) and ($named | is-not-empty))

    if $vouched or $trust_all { $TIER_TRUSTED } else { $TIER_NONE }
}

# Writes the links one per line, atomically; none removes the file.
export def links-save [file: path, links: list<string>, --mode: string = "644"]: nothing -> nothing {
    if ($links | is-empty) { rm --force $file; return }

    $links | each { $"($in)\n" } | str join | save-atomic $file --mode $mode
}

export def gateway-mac [link: string, gateway: string]: nothing -> string {
    let known = out ip neigh show $gateway dev $link | parse --regex 'lladdr (?<mac>\S+)' | get --optional 0.mac
    if $known != null { return $known }

    # fw-egress drops a ping out of an undecided link, arp sits below it
    out arping -c1 -w1 -I $link $gateway | parse --regex '(?m)^\w* reply from \S+ \[(?<mac>[0-9A-Fa-f:]+)\]'
    | get --optional 0.mac | default ""
}

# By ethtool -P, as addr_assign_type stays 3 after NM's scan mac; only an all-zero one (virtio) falls back to type 0.
export def hardware-mac-in-use [address: string, ethtool: string, assign_type: string]: nothing -> bool {
    let hardware = $ethtool | parse --regex 'Permanent address: (?<mac>\S+)' | get --optional 0.mac | default ""
        | str lowercase
    let address = $address | str trim | str lowercase

    if $address in ["" $NO_MAC] { return false }
    if $hardware in ["" $NO_MAC] { return (($assign_type | str trim) == $ASSIGN_PERMANENT) }

    $address == $hardware
}

# What a link sees of its default route, null without one; a link off its hardware mac asks its gateway nothing.
def link-observe [link: string]: nothing -> any {
    let gateway = route-gateway (out ip -4 route show default dev $link)
    if $gateway == null { return null }

    let address = try { open --raw $"/sys/class/net/($link)/address" } catch { "" }
    let assign_type = try { open --raw $"/sys/class/net/($link)/addr_assign_type" } catch { "" }

    if not (hardware-mac-in-use $address (out ethtool -P $link) $assign_type) {
        return {mac: "", gateway: $gateway, dhcp_server: null}
    }

    link-seen $link $gateway
}

# What a link on its hardware mac sees of its default route's gateway: its mac, its address, the dhcp server.
export def link-seen [link: string, gateway: string]: nothing -> record {
    let mac = gateway-mac $link $gateway | str lowercase
    {mac: $mac, gateway: $gateway, dhcp_server: (dhcp-server (out nmcli -t -f DHCP4.OPTION device show $link))}
}

def main [iface: string = "", action: string = ""]: nothing -> nothing {
    if $action not-in [up down] { return }
    if not (link-physical $iface) and $iface not-in (file-lines $TRUSTED_NETWORK) { return }

    let home_gateways = gateways-parse (file-lines $GATEWAYS)
    let trusted_gateways = file-lines $TRUSTED_GATEWAYS | str lowercase
    let trust_all = (untrusted-policy) == off

    let tiers = if ($home_gateways | is-empty) and ($trusted_gateways | is-empty) and not $trust_all { [] } else {
        glob /sys/class/net/* | path basename
        | where {|link| (link-physical $link) and not ($action == down and $link == $iface) }
        | each {|link|
            {link: $link, tier: (link-tier $home_gateways $trusted_gateways (link-observe $link) --trust-all=$trust_all)}
        }
    }

    let trusted = $tiers | where tier != $TIER_NONE | get link
    let home = $tiers | where tier == $TIER_HOME | get link
    links-save $HOME_NETWORK $home
    links-save $TRUSTED_NETWORK $trusted

    # one transaction per table so a trusted link never drops out in between
    for table in $TABLES {
        if (out nft list set inet $table trusted_links) == "" { continue }

        let add = if ($trusted | is-empty) { "" } else { $"add element inet ($table) trusted_links { ($trusted | str join ',') }\n" }
        let set = $"flush set inet ($table) trusted_links\n($add)" | ^nft -f - | complete

        if $set.exit_code != 0 { print -e $"home-network: ($table) trusted_links kept its old links: ($set.stderr | str trim)" }
    }

    ok $TOR_ROUTER home | ignore
}
