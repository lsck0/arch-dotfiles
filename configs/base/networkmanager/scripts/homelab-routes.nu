#!/usr/bin/env -S nu --no-config-file -I /var/lib/dotfiles/repo/scripts/lib
# NM dispatcher: on a home link the homelab subnets route via the lab's router from their own table, ahead of a
# full-tunnel vpn

use std/assert
use lib/dispatch.nu [HOME_NETWORK WG_IFACE attempt file-lines lab-env lab-nets link-domains link-physical out route-gateway]

const NM_CONF = "/etc/NetworkManager/NetworkManager.conf"
const NM = "org.freedesktop.NetworkManager"
const NM_PATH = "/org/freedesktop/NetworkManager"
const TABLE = "178"
# below wg-quick's suppress_prefixlength 0 rule and NM wireguard's
const PRIORITY = "30000"
const PRIORITY_WG_QUICK = 32764
const MIRROR_UPDATE = "/usr/local/bin/mirrorlist-update"
const MIRROR_LINE = "/etc/pacman.d/homelab-mirror"

# Queued, not waited on: a running sort holds the mirrorlist lock longer than NM's dispatcher timeout.
def mirror-place [line: string]: nothing -> nothing {
    if not ($MIRROR_UPDATE | path exists) or not ($MIRROR_LINE | path exists) { return }
    # nu evaluates a "--flag=(expr)" in the updater's argv, as root
    if $line !~ '^(Server=\S+)?$' { error make {msg: $"homelab-routes: ($MIRROR_LINE) holds no Server=<url> line"} }
    attempt systemd-run --no-block --quiet --collect $MIRROR_UPDATE homelab $line
}

def probe-host []: nothing -> string {
    file-lines $NM_CONF | where $it starts-with "uri=" | get --optional 0 | default ""
    | parse --regex '^uri=https?://(?<host>[^/:]+)' | get --optional 0.host | default ""
}

# The lab router when the link reaches it directly, else the link's gateway: that path needs the gateway's own route.
def lab-next-hop [router: string, iface: string, gateway: string]: nothing -> string {
    assert ($iface != "") "lab-next-hop: no link to look on"
    assert ($gateway != "") $"lab-next-hop: ($iface) has no gateway to fall back to"
    assert ($router !~ '/') $"lab-next-hop: ($router) is a subnet, no next hop"
    let path = out ip -4 route get $router oif $iface | lines | get --optional 0 | default ""
    if $router != "" and ($path | str contains $" dev ($iface) ") and not ($path | str contains " via ") {
        return $router
    }

    print --stderr $"homelab-routes: lab router '($router)' is not on ($iface)'s lan, the lab goes via ($gateway)"
    $gateway
}

def mirror-line []: nothing -> string {
    if ($MIRROR_LINE | path exists) { open --raw $MIRROR_LINE | str trim } else { "" }
}

def main [iface: string = "", action: string = ""]: nothing -> nothing {
    if $action not-in [up dhcp4-change down] { return }

    let lab = lab-env
    let nets = lab-nets $lab
    if ($lab.HOMELAB_DNS? | default "") == "" or ($nets | is-empty) { return }
    let metric = $lab.HOMELAB_UNREACHABLE_METRIC? | default ""

    assert ($WG_IFACE != "") "homelab-routes: an event without a link would count as the tunnel's"
    # a down flushes the table
    assert ($TABLE =~ '^\d+$') $"homelab-routes: ($TABLE) is a table by name"
    assert ($TABLE not-in ["0" "253" "254" "255"]) $"homelab-routes: table ($TABLE) is the machine's own"
    assert (($PRIORITY | into int) > 0) "homelab-routes: a rule ahead of the local table"
    assert (($PRIORITY | into int) < $PRIORITY_WG_QUICK) $"homelab-routes: a rule at ($PRIORITY) comes after the full tunnel's"
    # it would send every name to the lab's resolver
    if ($lab.HOMELAB_DOMAIN? | default "") =~ '^\.+$' { error make {msg: "homelab-routes: the lab's domain is the root zone"} }

    if $action == down {
        # wg0 gone while away: the lab mirror is out of reach and would stall pacman while it stays first
        if $iface == $WG_IFACE and (file-lines $HOME_NETWORK | is-empty) { mirror-place "" }
        out ip route flush table $TABLE dev $iface | ignore
        if (out ip route show table $TABLE | is-not-empty) { return }
        for net in $nets { out ip rule del to $net lookup $TABLE priority $PRIORITY | ignore }
        return
    }

    if $iface == $WG_IFACE and $action == up { return (mirror-place (mirror-line)) }
    if not (link-physical $iface) { return }

    # the persona dispatcher drops these on wg0 up; a stray link event must not re-add them under it
    let wg = $"/sys/class/net/($WG_IFACE)" | path exists
    if not $wg {
        for net in $nets { attempt ip route replace unreachable $net metric $metric }
    }

    let home = file-lines $HOME_NETWORK
    if $iface not-in $home {
        # the runtime dns override below outlives the link's home status; a reapply puts the profile's dns back
        let dns = out nmcli -g IP4.DNS device show $iface | lines | where $it != ""
        if $dns == [$lab.HOMELAB_DNS] { out nmcli device reapply $iface | ignore }

        # away with no tunnel the lab mirror only stalls pacman; an empty line drops it until home or wg0 is back
        if ($home | is-empty) and not $wg and $action == up { mirror-place "" }
        return
    }

    # NM resolves its connectivity probe on the link
    let domains = [($lab.HOMELAB_DOMAIN? | default '') (probe-host)] | where $it != "" | each { $"~($in)" }

    # NM re-pushes the link's resolved config on every ip change; the reapply re-enters here, so skip it
    let dns = out nmcli -g IP4.DNS,IP6.DNS device show $iface | lines | where $it != ""
    let current = link-domains $iface

    if $dns != [$lab.HOMELAB_DNS] or ($domains | any { $in not-in $current }) {
        (
            out nmcli device modify $iface ipv4.dns $lab.HOMELAB_DNS ipv4.dns-search ($domains | str join ",")
                ipv4.ignore-auto-dns yes ipv6.ignore-auto-dns yes
        ) | ignore

        # a probe that failed before the domains were in keeps LIMITED until NM's next periodic check
        attempt busctl call --expect-reply=false $NM $NM_PATH $NM CheckConnectivity
    }

    # NM's push right behind the reapply's own can still carry the router's yes
    out resolvectl default-route $iface no | ignore

    let gateway = route-gateway (out ip -4 route show default dev $iface)
    if $gateway == null { return }
    let hop = lab-next-hop ($lab.HOMELAB_ROUTER? | default "") $iface $gateway

    for net in $nets {
        attempt ip route replace $net via $hop dev $iface table $TABLE
        if (out ip rule list to $net lookup $TABLE | is-empty) {
            attempt ip rule add to $net lookup $TABLE priority $PRIORITY
        }
    }

    mirror-place (mirror-line)
}
