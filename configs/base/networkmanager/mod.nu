use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]
use scripts/lib/dispatch.nu [out route-gateway]
use scripts/home-network.nu [TIER_NONE dhcp-server gateway-mac gateways-parse link-tier]

export const meta = {
    packages: {native: [ethtool modemmanager networkmanager wpa_supplicant]}
    volatile: true
    secrets: [home-gateways trusted-gateways wifi]
    native_only: [system]
}

export const options = {
    untrusted_policy: {
        type: string
        default: firewall-only
        doc: ("On an untrusted network: lockdown-tor closes inbound and lets out only tor, dhcp and tunnels until a "
            + "VPN is up; firewall-only closes inbound and leaves egress open; off treats every network as trusted")
        label: "Untrusted networks"
        choices: [lockdown-tor firewall-only off]
    }
    portal_window_s: {
        type: int
        default: 300
        doc: "Seconds toggle-portal leaves a foreign link open for a captive portal's sign-in before the lockdown is back"
        label: "Captive portal window (s)"
        min: 30
        max: 900
    }
    home_wired: {
        type: bool?
        default: null
        doc: ("Ethernet keeps its hardware MAC and IPv6, so a home gateway can vouch for it (a desktop, a vm); null "
            + "detects it from the form factor")
        label: "Wired is home"
    }
    wake_on_lan: {
        type: bool
        default: false
        doc: "Wake on a magic packet over ethernet (udev sets it on every wired link, NetworkManager leaves it)"
        label: "Wake-on-LAN"
    }
    wifi_radio: {
        type: bool?
        default: null
        doc: ("Wi-Fi radio on at first boot; off on a desktop wired to the network, so only the link in use is up. "
            + "Later toggles (toggle-wifi) persist in NetworkManager's own state; null detects it")
        label: "Wi-Fi radio"
    }
    connectivity_check: {
        type: bool
        default: true
        doc: "Probe ping.archlinux.org over http every 10 minutes for internet and captive portals; off sends nothing"
        label: "Connectivity check"
    }
    home_gateways: {
        type: list<string>
        default: []
        doc: ("The home network's routers, the one with the homelab (its dns, routes, mirror, nas, printers), each "
            + "'<mac> <gateway address> <dhcp server identifier>' (a mac alone is only trusted), beside the admin's "
            + "configs/secrets/keys/home-gateways; home is trusted too")
    }
    trusted_gateways: {
        type: list<string>
        default: []
        doc: ("Router MACs of trusted networks: no lockdown, direct egress, the lan's inbound services, the hardware "
            + "MAC, but none of home's homelab wiring; beside the admin's configs/secrets/keys/trusted-gateways, "
            + "where toggle-trust-network adds the current one while unlocked")
    }
    homelab_dns: {
        type: string?
        default: $HOMELAB.router
        doc: "The homelab's split-horizon resolver, asked for homelab_domain out a home link (homelab machines); default the lab's router"
    }
    homelab_domain: {
        type: string?
        default: $HOMELAB.domain
        doc: "The homelab's DNS zone"
    }
    homelab_subnets: {
        type: list<string>
        default: $HOMELAB.subnets
        doc: "The homelab's subnets, routed straight out a home link and through wg0 elsewhere; default the lab's zones"
    }
}

const NM = "/etc/NetworkManager"
const DISPATCHERS = "/etc/NetworkManager/dispatcher.d"
const TRUSTED_NETWORK = "/run/trusted-network"
const LOCKDOWN_MARKER = "/run/persona-lockdown"
const MAC = '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$'
# home-network.nu's home-gateways line: the gateway's mac, then its address and the dhcp server identifier
const HOME_LINE = '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}(\s+(\d{1,3}\.){3}\d{1,3}\s+(\d{1,3}\.){3}\d{1,3})?$'
const IPV4 = '^(\d{1,3}\.){3}\d{1,3}$'
const CIDR4 = '^(\d{1,3}\.){3}\d{1,3}/\d{1,2}$'
const DOMAIN = '^[A-Za-z0-9.-]+$'
const ONLINE_TIMEOUT_S = 60
# behind wg0's routes and table 178's copies, so the lab fails fast off home
const HOMELAB_UNREACHABLE_METRIC = 4000
const ARPHRD_ETHER = "1"
const WIFI_OFF_MARK = "/var/lib/NetworkManager/dotfiles-wifi-off"
const VPN_IFACE = "proton0"
# NM's blocking hook before a link activates. A link to the script would not find its lib/, and only the tunnel has
# work here, so no other link's activation waits on nu
const PRE_UP = "#!/bin/sh
[ \"$1\" = @IFACE@ ] || exit 0
exec @SCRIPT@ \"$@\"
"

def ethernet-up []: nothing -> bool {
    ls /sys/class/net | get name | where {|n| ($n | path join device | path exists) and not ($n | path join wireless | path exists) }
        | where {|n| (file-trim ($n | path join type)) == $ARPHRD_ETHER }
        | any {|n| (file-trim ($n | path join carrier) "0") == "1" }
}

# A vm's nic is its host's virtual one, on the host's network wherever the host goes: its mac, the one the vm was given,
# tells no foreign network anything, so it stays, and the install's home answer can hold (VM run S-A).
export def detect [cfg: record]: nothing -> record {
    let desktop = $env.FORM_FACTOR? == "desktop"
    {home_wired: ($desktop or $env.FORM_FACTOR? == "vm"), wifi_radio: (not ($desktop and (ethernet-up)))}
}

def has-modem []: nothing -> bool {
    (
        (glob /sys/class/net/{wwan,wwp}* | append (glob /dev/cdc-wdm*) | is-not-empty)
        or ((which mmcli | is-not-empty) and (^mmcli -L | complete | get stdout | str contains /Modem/))
        or (^nmcli -t -f TYPE device | complete | get stdout | lines | any { $in == gsm })
    )
}

# Read as root by the dispatchers, tor-router and portmaster-bypass: only values of the shapes they expect.
def homelab-env [cfg: record]: nothing -> any {
    if not (platform-has homelab) or $cfg.homelab_dns == null or $cfg.homelab_domain == null { return null }
    let bad = [[$cfg.homelab_dns $IPV4] [$cfg.homelab_domain $DOMAIN]] ++ ($cfg.homelab_subnets | each { [$in $CIDR4] })
        | where {|v| not ($v.0 =~ $v.1) }
    if ($bad | is-not-empty) { error make {msg: $"networkmanager: homelab value ($bad.0.0) is not of its shape"} }
    let nets = $cfg.homelab_subnets | str join ' '
    let lab = $"HOMELAB_DNS=($cfg.homelab_dns)\nHOMELAB_DOMAIN=($cfg.homelab_domain)\nHOMELAB_NETS=\"($nets)\"\n"
    $"($lab)HOMELAB_UNREACHABLE_METRIC=($HOMELAB_UNREACHABLE_METRIC)\n"
}

export def system [cfg: record] {
    let home_wired = $cfg.home_wired
    for key in [[name shape what]; [home_gateways $HOME_LINE "a home gateway line"] [trusted_gateways $MAC "a mac"]] {
        let bad = $cfg | get $key.name | where not ($it =~ $key.shape)
        if ($bad | is-not-empty) { error make {msg: $"networkmanager: ($key.name) has ($bad | str join ', '), not ($key.what)"} }
    }
    let homelab = homelab-env $cfg
    let online = $"nm-online -q --timeout=($ONLINE_TIMEOUT_S) || echo 'networkmanager: still offline' >&2"
    let restart = [sh -c $"systemctl restart NetworkManager.service && ($online)"]
    let dispatcher = {|src, name| file-copy $src $"($DISPATCHERS)/($name)" --mode 755 }
    [
        (if (which ModemManager | is-not-empty) and (has-modem) { unit-enable ModemManager.service --now })
        # before the dispatchers: a missing policy means lockdown-tor, cutting this run's egress
        (file-text $"($NM)/untrusted-policy" $"($cfg.untrusted_policy)\n")
        (file-text $"($NM)/portal-seconds" $"($cfg.portal_window_s)\n")
        (if $env.FORM_FACTOR? == "vm" { file-text $"($NM)/vm-guest" "" })
        (if $homelab != null { file-text $"($NM)/homelab.env" $homelab })
        (file-copy config/NetworkManager.conf $"($NM)/NetworkManager.conf" --then $restart)
        (if not $cfg.connectivity_check {
            file-text $"($NM)/conf.d/30-no-connectivity-check.conf" "[connectivity]\nenabled=false\n" --then $restart
        })
        (dropin wpa_supplicant.service services/wpa-log-filter.conf)
        # NM's one auto wired profile serves every wired network, so a laptop's ethernet is never home (fail closed)
        (if $home_wired { file-copy config/home-wired.conf $"($NM)/conf.d/10-home-wired.conf" --then $restart })
        (if $cfg.wake_on_lan {[
            (file-copy config/wake-on-lan.link /etc/systemd/network/90-wake-on-lan.link
                --then (udev-reload --action=add --subsystem-match=net))
            (file-copy config/wake-on-lan.conf $"($NM)/conf.d/20-wake-on-lan.conf" --then $restart)
        ]})
        # a directory, which NM runs nothing in: the dispatchers' `use lib/dispatch.nu`
        (file-copy scripts/lib/dispatch.nu $"($DISPATCHERS)/lib/dispatch.nu")
        (do $dispatcher scripts/home-network.nu 70-home-network)
        (do $dispatcher scripts/homelab-routes.nu 80-homelab-routes)
        (do $dispatcher scripts/persona-dispatcher.nu 90-anonymous-persona)
        (file-text $"($DISPATCHERS)/pre-up.d/90-anonymous-persona" --mode 755 (
            $PRE_UP | str replace @IFACE@ $VPN_IFACE | str replace @SCRIPT@ $"($DISPATCHERS)/90-anonymous-persona"
        ))
        (step home ($home_wired | into string) ($cfg.trusted_gateways | str join ",") ...$cfg.home_gateways)
        (if $cfg.wifi_radio == false {
            exec "wifi radio off" [sh -c $"nmcli radio wifi off && touch ($WIFI_OFF_MARK)"] --creates $WIFI_OFF_MARK
        })
    ]
}

# One home-gateways line as the dispatcher reads it: lower case, single spaces.
def gateway-line []: string -> string { str trim | str lowercase | split row --regex '\s+' | str join " " }

def lines-of [file: path, shape: string]: nothing -> list<string> {
    file-lines $file | where $it =~ $shape | each { gateway-line }
}

def lines-save [file: path]: list<string> -> nothing { each { $"($in)\n" } | str join | save --force $file }

# Copies the secrets' list name into dest; a line of another shape (or none, --nonempty) fails and keeps the last copy.
def secret-import [name: string, shape: string, dest: path, what: string, --nonempty]: nothing -> nothing {
    let secret = system-secret $name
    if not ($secret | path exists) { return }
    let lines = open --raw $secret | lines
    let good = $lines | where $it =~ $shape
    if ($lines | any {|l| not ($l =~ $shape or $l =~ '^(#.*)?$') }) or ($nonempty and ($good | is-empty)) {
        error make {msg: $"networkmanager: ($name) is not ($what) per line, keeping ($dest)"}
    }
    $good | each { gateway-line } | lines-save $dest
}

# home-gateways = the secrets' lines (kept while locked) + the install answer (.local) + home_gateways;
# trusted-gateways = the secrets' trusted list (kept while locked) + trusted_gateways (comma-joined: a step takes
# strings), home's own counted by 70-home-network. The owner's macs live in secrets: the repo is public, and a mac is
# all a rogue access point needs to pass as trusted
export def home [home_wired: string, trusted: string, ...gateways: string]: nothing -> nothing {
    let secret_gateways = $"($NM)/home-gateways.secret"
    let secret_trusted = $"($NM)/trusted-gateways.secret"
    let secret_ssids = $"($NM)/home-ssids.secret"
    secret-import home-gateways $HOME_LINE $secret_gateways "one '<mac> <gateway> <dhcp server>'" --nonempty
    # may be empty: every trusted network can be dropped again
    secret-import trusted-gateways $MAC $secret_trusted "one mac address"
    let wifi = system-secret wifi
    if ($wifi | path exists) {
        open --raw $wifi | lines | each { split row "\t" | first } | where $it != "" | lines-save $secret_ssids
    }
    let local = lines-of $"($NM)/home-gateways.local" $HOME_LINE
    let want = (lines-of $secret_gateways $HOME_LINE) ++ $local ++ ($gateways | each { gateway-line }) | uniq
    $want | lines-save $"($NM)/home-gateways"
    let trusted_want = (lines-of $secret_trusted $MAC) ++ ($trusted | split row "," | where $it != "" | str lowercase) | uniq
    $trusted_want | lines-save $"($NM)/trusted-gateways"

    let ssids = file-lines $secret_ssids
    let profiles = ^nmcli -g UUID,TYPE connection show | lines | parse "{uuid}:{type}"
    let active = ^nmcli -g UUID connection show --active | lines
    for p in ($profiles | where type == 802-11-wireless) {
        let mac = ^nmcli -g 802-11-wireless.cloned-mac-address connection show $p.uuid | str trim
        if (^nmcli -g 802-11-wireless.ssid connection show $p.uuid | str trim) in $ssids and $mac != "permanent" {
            ^nmcli connection modify $p.uuid 802-11-wireless.cloned-mac-address permanent ipv6.method auto
            if $p.uuid in $active { ^nmcli connection up $p.uuid | ignore }
        }
    }
    if $home_wired == "true" {
        for p in ($profiles | where type == 802-3-ethernet) { ^nmcli connection modify $p.uuid ipv6.method auto }
    }
    let connected = ^nmcli -g DEVICE,STATE device | lines | parse "{dev}:{state}" | where state == connected | get dev
    let home_gateways = gateways-parse $want
    for dev in $connected { trusted-wifi-mac $dev $home_gateways $trusted_want $ssids }
    # 90 only lifts a lockdown on a link that just became trusted; 70 alone only refills the sets. Any other 90 up
    # restarts tor and portmaster, undoing an open portal or a stop by hand.
    for link in $connected {
        ^$"($DISPATCHERS)/70-home-network" $link up
        # its routes and split dns follow a changed script now, not at the link's next lease
        if ($"($DISPATCHERS)/80-homelab-routes" | path exists) { ^$"($DISPATCHERS)/80-homelab-routes" $link up }
        if not ($LOCKDOWN_MARKER | path exists) or $link not-in (file-lines $TRUSTED_NETWORK) { continue }
        let uuid = ^nmcli -g GENERAL.CON-UUID device show $link | str trim
        with-env {CONNECTION_UUID: $uuid} { ^$"($DISPATCHERS)/90-anonymous-persona" $link up }
    }
}

# A wifi whose gateway 70-home-network would trust keeps the hardware mac (it needs it); untrusted gets random back.
def trusted-wifi-mac [dev: string, home: table, trusted_macs: list<string>, ssids: list<string>]: nothing -> nothing {
    let uuid = ^nmcli -g GENERAL.CON-UUID device show $dev | str trim
    if $uuid == "" or (^nmcli -g connection.type connection show $uuid | str trim) != "802-11-wireless" { return }
    let gateway = route-gateway (^ip -4 route show default dev $dev)
    if $gateway == null { return }
    let seen = {
        mac: (gateway-mac $dev $gateway | str lowercase)
        gateway: $gateway
        dhcp_server: (dhcp-server (out nmcli -t -f DHCP4.OPTION device show $dev))
    }
    let trusted = (link-tier $home $trusted_macs $seen) != $TIER_NONE
    let permanent = (^nmcli -g 802-11-wireless.cloned-mac-address connection show $uuid | str trim) == "permanent"
    let ssid = ^nmcli -g 802-11-wireless.ssid connection show $uuid | str trim
    if $trusted and not $permanent {
        ^nmcli connection modify $uuid 802-11-wireless.cloned-mac-address permanent ipv6.method auto
    } else if not $trusted and $permanent and $ssid not-in $ssids {
        ^nmcli connection modify $uuid 802-11-wireless.cloned-mac-address ""
    } else { return }
    ^nmcli connection up $uuid | ignore
}
