#!/usr/bin/env -S nu --no-config-file -I /var/lib/dotfiles/repo/scripts/lib
# NM dispatcher: every link stays locked down until 70-home-network decided it trusted; the nas follows home only

use std/assert
use lib/dispatch.nu [
    HOME_NETWORK LOCKDOWN_MARKER TOR_ROUTER TRUSTED_NETWORK VPN_IFACE WG_IFACE attempt file-lines ipv6-method-set
    lab-env lab-nets link-domains link-physical ok out untrusted-policy
]

const SELF = path self
const TOR_MARKER = "/run/persona-tor"
# what tor-router routes into; without it fw-egress still holds, open only to pacman's escape
const TOR = "/usr/bin/tor"
const VM_GUEST = "/etc/NetworkManager/vm-guest"
# the install chain's unit: while it exists the chain downloads directly; its last step removes it and reboots
const STAGE_UNIT = "/etc/systemd/system/dotfiles-stage.service"
# protonvpn-netns' tunnel: its link lives in the namespace, its udp socket in ours with the fwmark
const NETNS = "protonvpn"
const NETNS_IFACE = "wg-protonvpn"
# base/networkmanager's portal_window_s; the fallback is its default
const PORTAL_FILE = "/etc/NetworkManager/portal-seconds"
const PORTAL_S = 300
const PORTAL_S_MAX = 900
const PORTAL_UNIT = "persona-portal"
# wg-quick's resolver on wg0 is awaited for these many polls
const WG_DNS_POLLS = 25
const WG_DNS_POLL = 200ms
# portal-end's saved link domains, as json
const PORTAL_DOMAINS_ENV = "PERSONA_PORTAL_DOMAINS"
const POLICIES = [lockdown-tor firewall-only off]
const IFNAME = '^[A-Za-z0-9_.-]{1,15}$'

def policy []: nothing -> string {
    let policy = untrusted-policy
    let policy = if $policy in [firewall-only off] { $policy } else { "lockdown-tor" }

    # tor would carry every download of the install through a few slow exits that some hosts refuse; inbound stays shut
    let held = if $policy == lockdown-tor and ($STAGE_UNIT | path exists) { "firewall-only" } else { $policy }
    assert ($held in $POLICIES) $"policy: no policy ($held)"
    # the install chain may open egress, never trust a network
    assert ($held != off or $policy == off) $"policy: ($policy) became off, every network trusted"
    $held
}

# The links NM has connected (not operstate: a cable without a profile is up, a modem reads unknown).
def connected []: nothing -> table<type: string, state: string, dev: string> {
    # DEVICE last: a bluetooth one is an address, its escaped colons stay in the remainder
    out nmcli -t -f TYPE,STATE,DEVICE device | lines
        | parse --regex '^(?<type>[^:]*):(?<state>[^:]*):(?<dev>.*)$' | where state == connected
}

# Whether any link is not trusted, by NM's state.
def foreign [policy: string]: nothing -> bool {
    assert ($policy in $POLICIES) $"foreign: no policy ($policy)"
    if $policy == off { return false }
    let links = connected

    # a modem's or a phone's DEVICE is not its interface; mobile data is never trusted
    if ($links | any { $in.type in [gsm bt] }) { return true }

    let physical = $links | where { link-physical $in.dev } | get dev
    # fail closed
    let trusted = file-lines $TRUSTED_NETWORK

    ($physical | is-empty) or ($physical | any { $in not-in $trusted })
}

def tor-missing []: nothing -> bool {
    not ($TOR | path exists) or not ($TOR_ROUTER | path exists)
}

# Switches to tor; gone names the tunnel going down, whose link may linger until NM deletes it.
def tor-on [policy: string, gone: string = ""]: nothing -> nothing {
    assert ($policy in $POLICIES) $"tor-on: no policy ($policy), a lockdown would stay without tor"
    # any other name leaves the tunnel going down counted as up, and tor off
    assert ($gone in ["" $VPN_IFACE $WG_IFACE]) $"tor-on: ($gone) is no tunnel"
    if $policy != lockdown-tor or (tor-missing) or ($VM_GUEST | path exists) { return }
    if ([$VPN_IFACE $WG_IFACE] | any {|t| $t != $gone and (ok ip link show $t) }) { return }
    if (ok systemctl is-active -q tor-router.service) { return }

    touch $TOR_MARKER
    ok systemctl start --no-block tor-router.service | ignore
}

def tor-off []: nothing -> nothing {
    assert ($TOR_MARKER != $LOCKDOWN_MARKER) "tor-off: removing its marker would lift the lockdown's"
    if not ($TOR_MARKER | path exists) { return }

    rm --force $TOR_MARKER
    ok systemctl stop --no-block tor-router.service | ignore
}

# Off under proton or a read netns mark (connmark clobbers wg's fwmark), and locked without tor (fw-egress blocks it).
def portmaster-on [policy: string, gone: string = ""]: nothing -> nothing {
    assert ($policy in $POLICIES) $"portmaster-on: no policy ($policy), portmaster would start in a lockdown"
    assert ($gone in ["" $VPN_IFACE]) $"portmaster-on: ($gone) is not the tunnel it stays off under"
    assert ($NETNS_IFACE != $VPN_IFACE) "portmaster-on: the namespace's tunnel has the name of ours"
    let locked = $policy == lockdown-tor and (foreign $policy)
    let mark_read = $locked or (ok systemctl is-active -q tor-router.service)

    if ($locked and (tor-missing)) or ($mark_read and (ok ip -n $NETNS link show $NETNS_IFACE)) {
        ok systemctl stop portmaster.service | ignore
        return
    }

    if $VPN_IFACE != $gone and (ok ip link show $VPN_IFACE) { return }
    if (ok systemctl is-active -q fw-inbound.service fw-lockdown.service) { ok systemctl start portmaster.service | ignore }
}

# A foreign link's dhcp search domains would route those names to its resolver, ahead of the global ~.
def foreign-dns [iface: string]: nothing -> nothing {
    # its result is ignored: a refused call would leave dhcp's domains routing to that resolver
    assert ($iface != "") "foreign-dns: no link"
    assert ($iface !~ '^-') $"foreign-dns: ($iface) is a flag to resolvectl"
    ok resolvectl domain $iface "" | ignore
    ok resolvectl default-route $iface no | ignore
}

# Portmaster's drop-in goes when it stops; strict dot would strand lab and lan names (no dot on 853). A home link asks
# only the lab resolver (80-homelab-routes), which serves no dot: opportunistic re-probes it after every grace period.
def link-tls [iface: string, trusted: bool]: nothing -> string {
    assert ($iface != "") "link-tls: no link"
    if (ok systemctl is-active -q portmaster.service) { return "no" }
    if not $trusted { return "yes" }

    let lab = $iface in (file-lines $HOME_NETWORK) and ((lab-env).HOMELAB_DNS? | default "") != ""

    if $lab { "no" } else { "opportunistic" }
}

def ipv6-set [dev: string, on: bool]: nothing -> nothing {
    assert ($dev != "") "ipv6-set: no link"
    assert ($dev not-in [all default lo]) $"ipv6-set: ($dev) is every link's setting"
    assert ($dev !~ '[/=\s]') $"ipv6-set: ($dev) names another key"
    ok sysctl -wq $"net.ipv6.conf.($dev).disable_ipv6=(if $on { 0 } else { 1 })" | ignore
}

def portal-open [iface: string]: nothing -> bool {
    assert ($iface != "") "portal-open: no link, an open portal would read as closed"
    ok systemctl is-active -q $"($PORTAL_UNIT)-($iface).timer"
}

def vpn-event [policy: string, action: string]: nothing -> nothing {
    assert ($VPN_IFACE != $WG_IFACE) "vpn-event: the lab's tunnel would count as the vpn, which routes everything"
    assert ($policy in $POLICIES) $"vpn-event: no policy ($policy)"
    match $action {
        # as root before the tunnel activates, so toggle-route asks for no portmaster stop of its own
        "pre-up" => { ok systemctl stop portmaster.service | ignore }
        "up" | "vpn-up" => {
            ok systemctl stop portmaster.service | ignore
            tor-off
            # proton's ~. would race resolved's quad9 per query
            foreign-dns $VPN_IFACE
        }
        "down" | "vpn-down" => {
            if (foreign $policy) { tor-on $policy $VPN_IFACE }
            portmaster-on $policy $VPN_IFACE
        }
    }
}

# wg-quick gives wg0 the lab's resolver inside the tunnel, and every name; that resolver speaks no dot and resolved asks
# nothing else, so each query failed over to a public resolver, which knows no internal service. The lab's own names go
# to it in the clear, inside the tunnel; every other name stays with the global dot servers. Never homelab_dns: the
# router's address in the house answers no one who comes in through the tunnel.
def lab-dns [lab: record]: nothing -> nothing {
    let domain = $lab.HOMELAB_DOMAIN? | default ""
    if $domain == "" { return }
    assert ($domain =~ '^[a-z0-9][a-z0-9.-]*$') $"lab-dns: ($domain) would claim more than the lab's names"
    assert ($WG_DNS_POLLS > 0) "lab-dns: wg-quick's own settings would land on top of these"

    # the link is up before wg-quick hands over its resolver, which sets the domain again
    for _ in 1..$WG_DNS_POLLS {
        if (out resolvectl dns $WG_IFACE | str replace --regex '^[^:]*:' "" | str trim) != "" { break }
        sleep $WG_DNS_POLL
    }

    ok resolvectl domain $WG_IFACE $"~($domain)" | ignore
    ok resolvectl default-route $WG_IFACE no | ignore
    ok resolvectl dnsovertls $WG_IFACE no | ignore
    # its split-horizon answers are not the ones the public zone signs
    ok resolvectl dnssec $WG_IFACE no | ignore
}

def wg-event [policy: string, action: string]: nothing -> nothing {
    assert ($WG_IFACE != $NETNS_IFACE) "wg-event: the namespace's tunnel has the lab tunnel's name"
    assert ($policy in $POLICIES) $"wg-event: no policy ($policy)"
    let lab = lab-env
    let metric = $lab.HOMELAB_UNREACHABLE_METRIC? | default ""

    match $action {
        "up" => {
            tor-off
            # the fallback sits above wg-quick's suppress_prefixlength rule and would shadow the tunnel
            for net in (lab-nets $lab) { ok ip route del unreachable $net metric $metric | ignore }
            lab-dns $lab
        }
        "down" => {
            if (foreign $policy) { tor-on $policy $WG_IFACE }
            for net in (lab-nets $lab) { ok ip route replace unreachable $net metric $metric | ignore }
        }
    }

    # a running tor route bypasses wg0's own subnet and lans
    ok $TOR_ROUTER home | ignore
}

# Captive portal mode: its pages live on the foreign network, out of reach of tor and strict dot.
def portal [iface: string]: nothing -> nothing {
    # it becomes nft syntax, a unit's name and an argument of the end's own call
    assert ($iface =~ $IFNAME) $"portal: ($iface) is no link name"
    assert ($iface not-in [$VPN_IFACE $WG_IFACE $NETNS_IFACE]) $"portal: ($iface) is a tunnel, no foreign network"
    assert ($PORTAL_DOMAINS_ENV =~ '^[A-Z_]+$') $"portal: systemd-run refuses the variable ($PORTAL_DOMAINS_ENV)"
    assert ($SELF | path exists) $"portal: ($SELF) is not there to end the window"
    assert ($PORTAL_S <= $PORTAL_S_MAX) "portal: the fallback is longer than the longest window"
    if $iface in (file-lines $TRUSTED_NETWORK) or (portal-open $iface) { return }
    let seconds = file-lines $PORTAL_FILE | get --optional 0 | default "" | if $in =~ '^[1-9]\d*$' { $in | into int } else { $PORTAL_S }
    if $seconds > $PORTAL_S_MAX { error make {msg: $"portal: ($PORTAL_FILE) opens the link for ($seconds) s, at most ($PORTAL_S_MAX)"} }

    # fw_egress is loaded only under lockdown-tor; strict dot still hides the portal's names without it
    let egress = ok nft list table inet fw_egress

    if $egress and not (ok nft add element inet fw_egress portal $"{ ($iface) timeout ($seconds)s }") {
        print --stderr $"portal: could not open fw_egress for ($iface)"
        exit 1
    }

    let domains = link-domains $iface
    # the domains are dhcp's words: an env var carries them, as nu would evaluate a "--flag=(expr)" one in argv
    let saved = $"($PORTAL_DOMAINS_ENV)=($domains | to json --raw)"
    let back = [--quiet --collect $"--unit=($PORTAL_UNIT)-($iface)" $"--on-active=($seconds)s" --setenv $saved $SELF $iface portal-end]

    if not (ok systemd-run ...$back) {
        if $egress { ok nft delete element inet fw_egress portal $"{ ($iface) }" | ignore }
        print --stderr $"portal: could not schedule its end for ($iface)"
        exit 1
    }

    tor-off

    # portmaster's dns intercept answers from its own dot upstream, never the link's dhcp resolver the portal needs
    ok systemctl stop portmaster.service | ignore
    ok resolvectl dnsovertls $iface no | ignore

    # the global ~. claims every name, so the link's dhcp resolver is asked only with a ~. of its own
    ok resolvectl domain $iface "~." | ignore
}

def portal-end [policy: string, iface: string, domains: list<string>]: nothing -> nothing {
    assert ($iface =~ $IFNAME) $"portal-end: ($iface) is no link name"
    assert ($policy in $POLICIES) $"portal-end: no policy ($policy)"
    assert ("" not-in $domains) "portal-end: a blank domain clears the saved ones"
    # gone by its own timeout unless toggle-portal ended the window early
    ok nft delete element inet fw_egress portal $"{ ($iface) }" | ignore

    # the window may have seen the network become trusted: only then are its own domains and resolver wanted back
    let trusted = $policy == off or $iface in (file-lines $TRUSTED_NETWORK)
    if $trusted {
        ok resolvectl domain $iface ...(if ($domains | is-empty) { [""] } else { $domains }) | ignore
    } else {
        foreign-dns $iface
    }

    if (foreign $policy) { tor-on $policy }
    portmaster-on $policy

    ok resolvectl dnsovertls $iface (link-tls $iface $trusted) | ignore
}

def link-event [policy: string, iface: string, action: string]: nothing -> nothing {
    # any other policy than the three would stop fw-egress below
    assert ($policy in $POLICIES) $"link-event: no policy ($policy)"
    assert ($action in [up down]) $"link-event: ($action) decides nothing about a link"
    assert ($iface =~ $IFNAME) $"link-event: ($iface) is no link name"
    assert ($iface not-in [$VPN_IFACE $WG_IFACE]) $"link-event: the tunnel ($iface) judged as a network"
    let uuid = $env.CONNECTION_UUID? | default ""

    if $policy != lockdown-tor {
        attempt systemctl stop fw-egress.service
    } else if not ($VM_GUEST | path exists) {
        attempt systemctl start fw-egress.service
    }

    # off treats every network as trusted; a down decides over the links still up, 70-home-network dropped the gone one
    let foreign = foreign $policy
    if not $foreign {
        if ($LOCKDOWN_MARKER | path exists) {
            rm --force $LOCKDOWN_MARKER
            # the conflict drops lockdown before the load, so a failed load would leave no table at all
            if not (ok systemctl start fw-inbound.service) { attempt systemctl start fw-lockdown.service }
            # a trusted link that came up beside a foreign one got ipv6 off; the foreign one's down lifts it here
            for dev in (connected | get dev | where { link-physical $in }) { ipv6-set $dev true }
        }

        ok systemctl unmask --runtime avahi-daemon.service | ignore
        ok systemctl start avahi-daemon.socket | ignore

        if $action == up {
            ipv6-set $iface true
            ipv6-method-set $uuid auto
            ok resolvectl dnsovertls $iface (link-tls $iface true) | ignore
        }
    } else {
        attempt systemctl start fw-lockdown.service
        # mask the daemon, a stop is undone by activation; the unix socket stays enabled for base/systemd
        ok systemctl stop avahi-daemon.socket | ignore
        ok systemctl mask --runtime --now avahi-daemon.service | ignore
        let untrusted = $iface not-in (file-lines $TRUSTED_NETWORK)

        if $action == up and $untrusted { foreign-dns $iface }

        if $action == up and $policy == lockdown-tor {
            ipv6-set $iface false
            if $untrusted { ipv6-method-set $uuid disabled }
        } else if $policy != lockdown-tor {
            ipv6-set $iface true
            if $untrusted { ipv6-method-set $uuid auto }
        }
    }

    # only on an up: a down at home has no route left, and the cifs umount would hang into the unit's timeout
    let away = (file-lines $HOME_NETWORK | is-empty) and not ($"/sys/class/net/($WG_IFACE)" | path exists)

    if $action == up and $away {
        ok systemctl stop --no-block mnt-homelab.mount mnt-labtokens.mount | ignore
    }

    if $foreign { tor-on $policy } else { tor-off }
    portmaster-on $policy
}

# Tor just became usable: redo only the tor decision; an open portal keeps it off until its end decides.
def tor-arrived [policy: string]: nothing -> nothing {
    assert ($PORTAL_UNIT =~ '^[a-z-]+$') $"tor-arrived: ($PORTAL_UNIT) is a pattern of its own, an open portal would go unseen"
    let portals = out systemctl list-units --type timer --state active --plain --no-legend $"($PORTAL_UNIT)-*.timer"
    if ($portals | str trim) != "" or not (foreign $policy) { return }

    tor-on $policy
    portmaster-on $policy
}

def main [iface: string = "", action: string = ""]: nothing -> nothing {
    assert ([$VPN_IFACE $WG_IFACE $NETNS_IFACE] | all { $in =~ $IFNAME }) "persona-dispatcher: a tunnel name no link can have"
    assert ($TOR_ROUTER != $TOR) "persona-dispatcher: the router's script is tor itself"
    let policy = policy

    if $iface == $VPN_IFACE or $env.VPN_IP_IFACE? == $VPN_IFACE { return (vpn-event $policy $action) }
    if $iface == $WG_IFACE { return (wg-event $policy $action) }
    if $action == portal-end {
        let domains = $env | get --optional $PORTAL_DOMAINS_ENV | default "[]" | from json
        return (portal-end $policy $iface $domains)
    }
    if $action == tor-arrived { return (tor-arrived $policy) }

    # toggle-firewall's way back to portmaster, decided here like on every link event
    if $action == portmaster { return (portmaster-on $policy) }
    if $action not-in [up down portal dhcp4-change dhcp6-change] or not ($iface =~ $IFNAME) { return }

    # an unplugged link's node is gone by its down, which under lockdown still re-decides over the links left
    let unplugged = $action == down and ($LOCKDOWN_MARKER | path exists)
    if not (link-physical $iface) and not $unplugged { return }

    if $action in [dhcp4-change dhcp6-change] {
        # NM pushes the link's resolved config again with every lease; an open portal keeps its own
        if $policy != off and $iface not-in (file-lines $TRUSTED_NETWORK) and not (portal-open $iface) { foreign-dns $iface }
        return
    }

    if $action == portal { portal $iface } else { link-event $policy $iface $action }
}
