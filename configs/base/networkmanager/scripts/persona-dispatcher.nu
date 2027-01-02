#!/usr/bin/env -S nu --no-config-file -I /var/lib/dotfiles/repo/scripts/lib
# NM dispatcher: every link stays locked down until 70-home-network decided it trusted; the nas follows home only

use std/assert
use lib/dispatch.nu [
    EDUVPN_IFACE HOME_NETWORK LOCKDOWN_MARKER TOR_ROUTER TRUSTED_NETWORK VPN_IFACE WG_IFACE attempt file-lines
    ipv6-method-set lab-env lab-nets link-domains link-physical ok out save-atomic untrusted-policy
]

const SELF = path self
const TOR_MARKER = "/run/persona-tor"
# the last link event left the machine foreign: what that took from the trusted links is still to be given back, also
# after toggle-firewall dropped the lockdown's own marker
const FOREIGN_MARKER = "/run/persona-foreign"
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
# a file per link with a portal window: its end, the wifi profile it holds for, the link's own domains
const PORTAL_WINDOWS = "/run/persona-portal"
# a tor route I chose, stopped for a window: back at its end
const PORTAL_TOR = "/run/persona-portal-tor"
const TIME_UNIT = "systemd-timesyncd.service"
# wg-quick's resolver on wg0 is awaited for these many polls
const WG_DNS_POLLS = 25
const WG_DNS_POLL = 200ms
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

# Seconds since boot, suspend included: a window must not outlast its end by a sleep, which stops its timer.
def uptime-seconds []: nothing -> int {
    let uptime = open --raw /proc/uptime | split row " " | first | into float | math floor
    assert ($uptime >= 0) $"uptime-seconds: ($uptime) before the boot"
    $uptime
}

# Every recorded window; one that does not read has ended.
def portal-windows []: nothing -> table<link: string, until: int, uuid: string, domains: list<string>> {
    if not ($PORTAL_WINDOWS | path exists) { return [] }
    assert (($PORTAL_WINDOWS | path type) == dir) $"portal-windows: ($PORTAL_WINDOWS) holds no windows"
    glob $"($PORTAL_WINDOWS)/*.json" | wrap file | insert link { $in.file | path parse | get stem } | where link =~ $IFNAME
    | each {|w|
        let saved = try {
            open --raw $w.file | from json | select until uuid domains | update until { into int }
        } catch { {until: 0, uuid: "", domains: []} }
        {link: $w.link} | merge $saved
    }
}

def portal-window-save [window: record]: nothing -> nothing {
    assert ($window.link =~ $IFNAME) $"portal-window-save: ($window.link) is no link name"
    assert ("" not-in $window.domains) "portal-window-save: a blank domain clears the saved ones"
    ^mkdir -p $PORTAL_WINDOWS
    $window | reject link | to json --raw | save-atomic $"($PORTAL_WINDOWS)/($window.link).json" --mode 600
}

# The links whose window is open: before its end, and with the timer that closes it still there.
def portals-open []: nothing -> list<string> {
    assert ($PORTAL_UNIT =~ '^[a-z-]+$') $"portals-open: ($PORTAL_UNIT) is no unit's name, every window would read as closed"
    assert ($PORTAL_S_MAX > 0) "portals-open: no window could be open"
    let now = uptime-seconds
    portal-windows | where {|w| $w.until > $now and $w.until <= $now + $PORTAL_S_MAX }
        | where {|w| ok systemctl is-active -q $"($PORTAL_UNIT)-($w.link).timer" } | get link
}

# Switches to tor; gone names the tunnel going down, whose link may linger until NM deletes it. An open portal window
# keeps tor and portmaster off, whatever else happens, until its end decides.
def tor-on [policy: string, gone: string = ""]: nothing -> nothing {
    assert ($policy in $POLICIES) $"tor-on: no policy ($policy), a lockdown would stay without tor"
    # any other name leaves the tunnel going down counted as up, and tor off
    assert ($gone in ["" $VPN_IFACE $WG_IFACE $EDUVPN_IFACE]) $"tor-on: ($gone) is no tunnel"
    if $policy != lockdown-tor or (tor-missing) or ($VM_GUEST | path exists) { return }
    if ([$VPN_IFACE $WG_IFACE $EDUVPN_IFACE] | any {|t| $t != $gone and (ok ip link show $t) }) { return }
    if (ok systemctl is-active -q tor-router.service) or (portals-open | is-not-empty) { return }

    touch $TOR_MARKER
    ok systemctl start --no-block tor-router.service | ignore
}

def tor-off []: nothing -> nothing {
    assert ($TOR_MARKER != $LOCKDOWN_MARKER) "tor-off: removing its marker would lift the lockdown's"
    if not ($TOR_MARKER | path exists) { return }

    rm --force $TOR_MARKER
    ok systemctl stop --no-block tor-router.service | ignore
}

# Off under proton, eduvpn or a read netns mark (connmark clobbers wg's fwmark), and locked without tor (fw-egress
# blocks it).
def portmaster-on [policy: string, gone: string = ""]: nothing -> nothing {
    assert ($policy in $POLICIES) $"portmaster-on: no policy ($policy), portmaster would start in a lockdown"
    assert ($gone in ["" $VPN_IFACE $EDUVPN_IFACE]) $"portmaster-on: ($gone) is not a tunnel it stays off under"
    assert ($NETNS_IFACE != $VPN_IFACE) "portmaster-on: the namespace's tunnel has the name of ours"
    let locked = $policy == lockdown-tor and (foreign $policy)
    let mark_read = $locked or (ok systemctl is-active -q tor-router.service)

    if ($locked and (tor-missing)) or ($mark_read and (ok ip -n $NETNS link show $NETNS_IFACE)) {
        ok systemctl stop portmaster.service | ignore
        return
    }

    if ([$VPN_IFACE $EDUVPN_IFACE] | any {|t| $t != $gone and (ok ip link show $t) }) or (portals-open | is-not-empty) { return }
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

# Gives link the lab's names alone, in the clear, as the lab's resolver speaks no dot; false when a part of it failed.
def lab-names [link: string, domain: string]: nothing -> bool {
    assert ($link != "") "lab-names: no link"
    assert ($domain =~ '^[a-z0-9][a-z0-9.-]*$') $"lab-names: ($domain) would claim more than the lab's names"
    [[default-route $link no] [domain $link $"~($domain)"] [dnsovertls $link no]] | each {|args| ok resolvectl ...$args } | all { $in }
}

# Under proton NM withholds a home link's dns, and each of its pushes drops the link's dot setting. The lab's resolver
# goes in last, only on a link that takes no other name to it.
def home-dns []: nothing -> nothing {
    let lab = lab-env
    let resolver = $lab.HOMELAB_DNS? | default ""
    let domain = $lab.HOMELAB_DOMAIN? | default ""
    if $resolver == "" or $domain == "" { return }
    assert ($resolver =~ '^[0-9.]+$') $"home-dns: ($resolver) is no address"
    assert ($HOME_NETWORK != $TRUSTED_NETWORK) "home-dns: every trusted network would be asked for the lab's names"
    let vpn = ok ip link show $VPN_IFACE

    for link in (file-lines $HOME_NETWORK) {
        if not $vpn {
            ok resolvectl dnsovertls $link (link-tls $link true) | ignore
        } else if (lab-names $link $domain) {
            ok resolvectl dns $link $resolver | ignore
        } else {
            print --stderr $"home-dns: ($link) could not be held to the lab's names, they stay unresolved under the vpn"
        }
    }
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
            home-dns
        }
        "down" | "vpn-down" => {
            if (foreign $policy) { tor-on $policy $VPN_IFACE }
            portmaster-on $policy $VPN_IFACE
        }
    }
}

# The university's resolver speaks no dot, and only it knows the internal names. NM's pushes drop the setting.
def eduvpn-dns []: nothing -> nothing {
    assert ($EDUVPN_IFACE =~ $IFNAME) $"eduvpn-dns: ($EDUVPN_IFACE) is no link name"
    assert ($EDUVPN_IFACE != $WG_IFACE) "eduvpn-dns: the lab's tunnel would lose its own settings"
    if (ok ip link show $EDUVPN_IFACE) { ok resolvectl dnsovertls $EDUVPN_IFACE no | ignore }
}

def eduvpn-event [policy: string, action: string]: nothing -> nothing {
    assert ($EDUVPN_IFACE not-in [$VPN_IFACE $WG_IFACE]) "eduvpn-event: another tunnel has its name"
    assert ($policy in $POLICIES) $"eduvpn-event: no policy ($policy)"
    match $action {
        # before the first handshake, whose fwmark portmaster would clobber
        "pre-up" => { ok systemctl stop portmaster.service | ignore }
        "up" => {
            ok systemctl stop portmaster.service | ignore
            tor-off
            eduvpn-dns
        }
        "down" => {
            if (foreign $policy) { tor-on $policy $EDUVPN_IFACE }
            portmaster-on $policy $EDUVPN_IFACE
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
    assert ($WG_IFACE != "") "lab-dns: no tunnel to ask through"
    assert ($WG_DNS_POLLS > 0) "lab-dns: wg-quick's own settings would land on top of these"

    # the link is up before wg-quick hands over its resolver, which sets the domain again
    for _ in 1..$WG_DNS_POLLS {
        if (out resolvectl dns $WG_IFACE | str replace --regex '^[^:]*:' "" | str trim) != "" { break }
        sleep $WG_DNS_POLL
    }

    lab-names $WG_IFACE $domain | ignore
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

# The link's own dhcp resolver, in the clear: the global ~. claims every name, so it is asked only with a ~. of its own.
def portal-dns [iface: string]: nothing -> nothing {
    assert ($iface =~ $IFNAME) $"portal-dns: ($iface) is no link name"
    assert ($iface not-in [$VPN_IFACE $WG_IFACE]) $"portal-dns: every name in the clear through ($iface)"
    ok resolvectl dnsovertls $iface no | ignore
    ok resolvectl domain $iface "~." | ignore
}

# Captive portal mode: its pages live on the foreign network, out of reach of tor and strict dot.
def portal [iface: string]: nothing -> nothing {
    # it becomes nft syntax, a unit's name, a file's name and an argument of the end's own call
    assert ($iface =~ $IFNAME) $"portal: ($iface) is no link name"
    assert ($iface not-in [$VPN_IFACE $WG_IFACE $NETNS_IFACE]) $"portal: ($iface) is a tunnel, no foreign network"
    assert ($SELF | path exists) $"portal: ($SELF) is not there to end the window"
    assert ($PORTAL_S <= $PORTAL_S_MAX) "portal: the fallback is longer than the longest window"
    if $iface in (file-lines $TRUSTED_NETWORK) or $iface in (portals-open) { return }
    let seconds = file-lines $PORTAL_FILE | get --optional 0 | default "" | if $in =~ '^[1-9]\d*$' { $in | into int } else { $PORTAL_S }
    if $seconds > $PORTAL_S_MAX { error make {msg: $"portal: ($PORTAL_FILE) opens the link for ($seconds) s, at most ($PORTAL_S_MAX)"} }

    # fw_egress is loaded only under lockdown-tor; strict dot still hides the portal's names without it
    let egress = ok nft list table inet fw_egress
    let tor_chosen = (ok systemctl is-active -q tor-router.service) and not ($TOR_MARKER | path exists)

    # beside the window fw_egress takes over from tor, but not on a trusted link, nor under another policy
    if $tor_chosen and (not $egress or (file-lines $TRUSTED_NETWORK | is-not-empty)) {
        print --stderr "the Tor route is on and only it holds the other traffic, switch to Direct first"
        exit 1
    }

    if $egress and not (ok nft add element inet fw_egress portal $"{ ($iface) timeout ($seconds)s }") {
        print --stderr $"portal: could not open fw_egress for ($iface)"
        exit 1
    }

    let back = [--quiet --collect $"--unit=($PORTAL_UNIT)-($iface)" $"--on-active=($seconds)s" $SELF $iface portal-end]

    if not (ok systemd-run ...$back) {
        if $egress { ok nft delete element inet fw_egress portal $"{ ($iface) }" | ignore }
        print --stderr $"portal: could not schedule its end for ($iface)"
        exit 1
    }

    # a wifi that rejoins its network, as many portals make it, keeps the window; a cable may lead anywhere
    let wifi = $"/sys/class/net/($iface)/wireless" | path exists
    let uuid = if $wifi { out nmcli -g GENERAL.CON-UUID device show $iface | str trim } else { "" }
    portal-window-save {link: $iface, until: ((uptime-seconds) + $seconds), uuid: $uuid, domains: (link-domains $iface)}

    # from here on a window that is cut short finds its way back at the next event
    if $tor_chosen {
        touch $PORTAL_TOR
        ok systemctl stop --no-block tor-router.service | ignore
    } else {
        tor-off
    }

    # portmaster's dns intercept answers from its own dot upstream, never the link's dhcp resolver the portal needs
    ok systemctl stop portmaster.service | ignore
    portal-dns $iface

    # a clock that was reset fails tor and strict dot: fw_egress lets time sync out now, asking for its servers like
    # every lookup in the window; restarted, it asks at once and without dnssec, which needs the clock too
    ok systemctl try-restart --no-block $TIME_UNIT | ignore
}

# Closes a window and puts back what it lowered; run again after it was cut short, it does the rest.
def portal-end [policy: string, iface: string]: nothing -> nothing {
    assert ($iface =~ $IFNAME) $"portal-end: ($iface) is no link name"
    assert ($policy in $POLICIES) $"portal-end: no policy ($policy)"
    assert ($iface not-in [$VPN_IFACE $WG_IFACE]) $"portal-end: the tunnel ($iface) never had a window"
    assert ($PORTAL_TOR != $TOR_MARKER) "portal-end: the tor I chose would come back as the dispatcher's"
    let file = $"($PORTAL_WINDOWS)/($iface).json"
    let window = portal-windows | where link == $iface | get --optional 0

    # ended first, so nothing below is held back by it; the record stays until all of it is done
    if $window != null { try { portal-window-save ($window | update until 0) } catch { rm --force $file } }

    # gone by its own timeout unless toggle-portal ended the window early
    ok nft delete element inet fw_egress portal $"{ ($iface) }" | ignore

    # the window may have seen the network become trusted: only then are its own domains and resolver wanted back, and
    # NM's own push for a link that was rejoined meanwhile is newer than the saved ones
    let trusted = $policy == off or $iface in (file-lines $TRUSTED_NETWORK)
    if not $trusted {
        foreign-dns $iface
    } else if $window != null and (link-domains $iface) == ["~."] {
        ok resolvectl domain $iface ...(if ($window.domains | is-empty) { [""] } else { $window.domains }) | ignore
    }

    let tor_due = ($PORTAL_TOR | path exists) and (portals-open | is-empty)
    let tor_back = $tor_due and (ok systemctl start --no-block tor-router.service)
    if $tor_back {
        # unmarked, as I chose it: no trusted link stops it
        rm --force $TOR_MARKER $PORTAL_TOR
    } else if (foreign $policy) {
        tor-on $policy
    }
    portmaster-on $policy

    ok resolvectl dnsovertls $iface (link-tls $iface $trusted) | ignore

    if $tor_due and not $tor_back {
        print --stderr "portal-end: the tor route did not come back, tried again at the next event"
        return
    }
    rm --force $file
}

# Ends every window that is over: past its end (a suspend stops the timer), its timer gone, its link up on another
# network, or the rest of the machine no longer held by fw_egress alone.
def portals-settle [policy: string, iface: string, action: string]: nothing -> nothing {
    assert ($policy in $POLICIES) $"portals-settle: no policy ($policy)"
    assert ($action != portal-end) "portals-settle: an end would end itself"
    assert ($PORTAL_TOR != $PORTAL_WINDOWS) "portals-settle: the note of my tor route would replace the windows"
    let windows = portal-windows
    if ($windows | is-empty) { return }

    let open = portals-open
    let uuid = $env.CONNECTION_UUID? | default ""
    let bare = ($PORTAL_TOR | path exists) and (file-lines $TRUSTED_NETWORK | is-not-empty)
    let over = $bare or not (foreign $policy)
    let ended = $windows | where {|w|
        let moved = $action == up and $w.link == $iface and ($w.uuid == "" or $w.uuid != $uuid)
        $over or $moved or $w.link not-in $open
    }

    for window in $ended {
        ok systemctl stop $"($PORTAL_UNIT)-($window.link).timer" | ignore
        portal-end $policy $window.link
    }
}

# NM pushes a link's resolved config again with every up and lease: an untrusted one loses it, an open portal's gets the
# window's own back.
def untrusted-dns [iface: string]: nothing -> nothing {
    assert ($iface =~ $IFNAME) $"untrusted-dns: ($iface) is no link name"
    assert ($iface not-in [$VPN_IFACE $WG_IFACE]) $"untrusted-dns: ($iface) is a tunnel"
    if $iface in (portals-open) { portal-dns $iface } else { foreign-dns $iface }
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
        if ([$LOCKDOWN_MARKER $FOREIGN_MARKER] | any { path exists }) {
            # a trusted link that came up beside a foreign one got ipv6 off; the foreign one's down lifts it here
            for dev in (connected | get dev | where { link-physical $in }) { ipv6-set $dev true }
        }

        # gone when toggle-firewall set the inbound rules meanwhile: that choice stays
        if ($LOCKDOWN_MARKER | path exists) {
            rm --force $LOCKDOWN_MARKER
            # the conflict drops lockdown before the load, so a failed load would leave no table at all
            if not (ok systemctl start fw-inbound.service) { attempt systemctl start fw-lockdown.service }
        }

        ok systemctl unmask --runtime avahi-daemon.service | ignore
        ok systemctl start avahi-daemon.socket | ignore

        if $action == up {
            ipv6-set $iface true
            ipv6-method-set $uuid auto
            ok resolvectl dnsovertls $iface (link-tls $iface true) | ignore
        }
    } else {
        touch $FOREIGN_MARKER
        attempt systemctl start fw-lockdown.service
        # mask the daemon, a stop is undone by activation; the unix socket stays enabled for base/systemd
        ok systemctl stop avahi-daemon.socket | ignore
        ok systemctl mask --runtime --now avahi-daemon.service | ignore
        let untrusted = $iface not-in (file-lines $TRUSTED_NETWORK)

        if $action == up and $untrusted { untrusted-dns $iface }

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
    # last, so a run cut short before it leaves the clean-up due
    if not $foreign { rm --force $FOREIGN_MARKER }
}

# Tor just became usable: redo only the tor decision.
def tor-arrived [policy: string]: nothing -> nothing {
    assert ($policy in $POLICIES) $"tor-arrived: no policy ($policy)"
    if not (foreign $policy) { return }

    tor-on $policy
    portmaster-on $policy
}

def main [iface: string = "", action: string = ""]: nothing -> nothing {
    assert ([$VPN_IFACE $WG_IFACE $EDUVPN_IFACE $NETNS_IFACE] | all { $in =~ $IFNAME }) "persona-dispatcher: a tunnel name no link can have"
    assert ($TOR_ROUTER != $TOR) "persona-dispatcher: the router's script is tor itself"
    let policy = policy

    if $action == portal-end { return (portal-end $policy $iface) }
    # a tunnel waits for its pre-up
    if $action != pre-up { portals-settle $policy $iface $action }

    if $action == dns-change {
        for link in (portals-open) { portal-dns $link }
        eduvpn-dns
        return (home-dns)
    }

    if $iface == $VPN_IFACE or $env.VPN_IP_IFACE? == $VPN_IFACE { return (vpn-event $policy $action) }
    if $iface == $WG_IFACE { return (wg-event $policy $action) }
    if $iface == $EDUVPN_IFACE { return (eduvpn-event $policy $action) }
    if $action == tor-arrived { return (tor-arrived $policy) }

    # toggle-firewall's way back to portmaster, decided here like on every link event
    if $action == portmaster { return (portmaster-on $policy) }
    if $action not-in [up down portal dhcp4-change dhcp6-change] or not ($iface =~ $IFNAME) { return }

    # an unplugged link's node is gone by its down, which on a foreign machine still re-decides over the links left
    let unplugged = $action == down and ([$LOCKDOWN_MARKER $FOREIGN_MARKER] | any { path exists })
    if not (link-physical $iface) and not $unplugged { return }

    if $action in [dhcp4-change dhcp6-change] {
        if $policy != off and $iface not-in (file-lines $TRUSTED_NETWORK) { untrusted-dns $iface }
        return
    }

    if $action == portal { portal $iface } else { link-event $policy $iface $action }
}
