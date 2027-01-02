use std/assert
use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]
use scripts/lib/dispatch.nu [EDUVPN_IFACE LOCKDOWN_MARKER TRUSTED_NETWORK VPN_IFACE ipv6-method-set route-gateway]
use scripts/home-network.nu [TIER_NONE gateways-parse link-seen link-tier links-save]

export const meta = {
    packages: {native: [ethtool modemmanager networkmanager wpa_supplicant]}
    volatile: true
    secrets: [home-gateways trusted-gateways trusted-wifi wifi]
    native_only: [system]
    # the home step merges them from the secrets, .local and options
    writes: [
        /etc/NetworkManager/home-gateways /etc/NetworkManager/trusted-gateways /etc/NetworkManager/home-gateways.secret
        /etc/NetworkManager/trusted-gateways.secret /etc/NetworkManager/home-ssids.secret /etc/NetworkManager/trusted-wifi
    ]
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
        label: "Homelab DNS"
    }
    homelab_router: {
        type: string
        default: $HOMELAB.router
        doc: ("The homelab's router on the home lan, the next hop for homelab_subnets out a home link; the link's "
            + "gateway only when it is not on that lan; default the lab's router")
    }
    homelab_domain: {
        type: string?
        default: $HOMELAB.domain
        doc: "The homelab's DNS zone"
    }
    homelab_subnets: {
        type: list<string>
        default: $HOMELAB.subnets
        doc: "The homelab's subnets, routed via homelab_router out a home link and through wg0 elsewhere; default the lab's zones"
    }
}

const NM = "/etc/NetworkManager"
const DISPATCHERS = "/etc/NetworkManager/dispatcher.d"
const MAC = '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$'
# home-network.nu's home-gateways line: the gateway's mac, then its address and the dhcp server identifier
const HOME_LINE = '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}(\s+(\d{1,3}\.){3}\d{1,3}\s+(\d{1,3}\.){3}\d{1,3})?$'
const IPV4 = '^(\d{1,3}\.){3}\d{1,3}$'
const CIDR4 = '^(\d{1,3}\.){3}\d{1,3}/\d{1,2}$'
const DOMAIN = '^[A-Za-z0-9.-]+$'
const ONLINE_TIMEOUT_S = 60
# behind wg0's routes and table 178's copies, so the lab fails fast off home
const HOMELAB_UNREACHABLE_METRIC = 4000
# NM's per-device default, a mobile modem's
const NM_METRIC_MAX = 700
const ARPHRD_ETHER = "1"
const WIFI_OFF_MARK = "/var/lib/NetworkManager/dotfiles-wifi-off"
# NM's blocking pre-up hook: a symlink would not find lib/, and only these tunnels' activation waits on nu
const PRE_UP = "#!/bin/sh
case \"$1\" in @IFACES@) ;; *) exit 0 ;; esac
exec @SCRIPT@ \"$@\"
"

def ethernet-up []: nothing -> bool {
    ls /sys/class/net | get name | where {|n| ($n | path join device | path exists) and not ($n | path join wireless | path exists) }
        | where {|n| (file-trim ($n | path join type)) == $ARPHRD_ETHER }
        | any {|n| (file-trim ($n | path join carrier) "0") == "1" }
}

# A vm's nic is its host's virtual one: its given mac tells a foreign network nothing, so home_wired holds there.
export def detect [cfg: record]: nothing -> record {
    let desktop = $env.FORM_FACTOR? == "desktop"
    {home_wired: ($desktop or $env.FORM_FACTOR? == "vm"), wifi_radio: (not ($desktop and (ethernet-up)))}
}

def has-modem []: nothing -> bool {
    (
        (glob /sys/class/net/{wwan,wwp}* | append (glob /dev/cdc-wdm*) | is-not-empty)
        or ((command-exists mmcli) and (^mmcli -L | complete | get stdout | str contains /Modem/))
        or (^nmcli -t -f TYPE device | complete | get stdout | lines | any { $in == gsm })
    )
}

# Read as root by the dispatchers, tor-router and portmaster-bypass: only values of the shapes they expect.
def homelab-env [cfg: record]: nothing -> any {
    if not (platform-has homelab) or $cfg.homelab_dns == null or $cfg.homelab_domain == null { return null }

    let shaped = [[$cfg.homelab_dns $IPV4] [$cfg.homelab_router $IPV4] [$cfg.homelab_domain $DOMAIN]]
    let bad = $shaped ++ ($cfg.homelab_subnets | each { [$in $CIDR4] })
        | where {|v| not ($v.0 =~ $v.1) }

    if ($bad | is-not-empty) { error make {msg: $"networkmanager: homelab value ($bad.0.0) is not of its shape"} }

    # one of these takes every route or every name to the lab
    if ($cfg.homelab_subnets | any { str ends-with "/0" }) {
        error make {msg: "networkmanager: homelab_subnets has the whole internet"}
    }
    if $cfg.homelab_domain =~ '^\.+$' { error make {msg: "networkmanager: homelab_domain is the root zone"} }

    let nets = $cfg.homelab_subnets | str join ' '
    let lab = $"HOMELAB_DNS=($cfg.homelab_dns)\nHOMELAB_ROUTER=($cfg.homelab_router)\nHOMELAB_DOMAIN=($cfg.homelab_domain)\n"

    let text = $"($lab)HOMELAB_NETS=\"($nets)\"\nHOMELAB_UNREACHABLE_METRIC=($HOMELAB_UNREACHABLE_METRIC)\n"
    let assignment = '^HOMELAB_[A-Z_]+=("[^"$`\\]*"|[\w./-]+)$'
    assert ($text | lines | all { $in =~ $assignment }) $"networkmanager: homelab.env is more than assignments: ($text)"
    assert ($HOMELAB_UNREACHABLE_METRIC > $NM_METRIC_MAX) "networkmanager: the unreachable routes would win over a link's own"
    $text
}

export def system [cfg: record] {
    let home_wired = $cfg.home_wired
    assert ($cfg.untrusted_policy in $options.untrusted_policy.choices) $"networkmanager: no policy ($cfg.untrusted_policy)"
    let window = $options.portal_window_s
    assert ($cfg.portal_window_s in $window.min..$window.max) $"networkmanager: a portal window of ($cfg.portal_window_s) s"

    for key in [[name shape what]; [home_gateways $HOME_LINE "a home gateway line"] [trusted_gateways $MAC "a mac"]] {
        let bad = $cfg | get $key.name | where not ($it =~ $key.shape)
        if ($bad | is-not-empty) { error make {msg: $"networkmanager: ($key.name) has ($bad | str join ', '), not ($key.what)"} }
    }

    let homelab = homelab-env $cfg
    let online = $"nm-online -q --timeout=($ONLINE_TIMEOUT_S) || echo 'networkmanager: still offline' >&2"
    let restart = [sh -c $"systemctl restart NetworkManager.service && ($online)"]
    let scripts = glob scripts/*.nu
    # run by NM, they find the engine's network.nu only through this
    let lib_flag = $"-I ($SYSTEM_REPO)/scripts/lib"
    assert ($scripts | all { open --raw $in | lines | first | str contains $lib_flag }) "networkmanager: a dispatcher that would not start"
    let pre_up = $PRE_UP | str replace @IFACES@ $"($VPN_IFACE)|($EDUVPN_IFACE)" | str replace @SCRIPT@ $"($DISPATCHERS)/90-anonymous-persona"
    assert ($pre_up !~ '@[A-Z]+@') "networkmanager: the pre-up hook keeps a placeholder"
    assert ($pre_up | str contains $" in ($VPN_IFACE)|($EDUVPN_IFACE)\) ;;") "networkmanager: the pre-up hook blocks other links than the tunnels"
    let dispatcher = {|src, name| file-copy $src $"($DISPATCHERS)/($name)" --mode 755 }

    [
        (if (command-exists ModemManager) and (has-modem) { unit-enable ModemManager.service --now })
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
        # the private ca of Goettingen's eduroam login servers, named by the shell's network-wifi.nu; valid until 2056
        (file-copy config/gwdg-eduroam-ca.pem $"($NM)/certs/gwdg-eduroam-ca.pem")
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
        (file-text $"($DISPATCHERS)/pre-up.d/90-anonymous-persona" --mode 755 $pre_up)
        (step home ($home_wired | into string) ($cfg.trusted_gateways | str join ",") ...$cfg.home_gateways)
        (if $cfg.wifi_radio == false {
            exec "wifi radio off" [sh -c $"nmcli radio wifi off && touch ($WIFI_OFF_MARK)"] --creates $WIFI_OFF_MARK
        })
    ]
}

# the gateway macs and home ssids: only the root dispatcher reads them, and they name the home to any local account
const PRIVATE_MODE = "600"

# One home-gateways line as the dispatcher reads it: lower case, single spaces.
def gateway-line []: string -> string { str trim | str lowercase | split row --regex '\s+' | str join " " }

def lines-of [file: path, shape: string]: nothing -> list<string> {
    assert ($shape =~ '^\^.*\$$') $"lines-of: ($shape) takes a line with junk around it"
    file-lines $file | where $it =~ $shape | each { gateway-line }
}

# Copies the secrets' list name into dest; a line of another shape (or none, --nonempty) fails and keeps the last copy.
def secret-import [name: string, shape: string, dest: path, what: string, --nonempty]: nothing -> nothing {
    assert ($name in $meta.secrets) $"networkmanager: ($name) is read but not declared in secrets"
    assert ($dest in $meta.writes) $"networkmanager: ($dest) is written but not declared in writes"
    let secret = system-secret $name
    if not ($secret | path exists) { return }

    let lines = open --raw $secret | lines
    let good = $lines | where $it =~ $shape

    if ($lines | any {|l| not ($l =~ $shape or $l =~ '^(#.*)?$') }) or ($nonempty and ($good | is-empty)) {
        error make {msg: $"networkmanager: ($name) is not ($what) per line, keeping ($dest)"}
    }

    links-save $dest ($good | each { gateway-line }) --mode $PRIVATE_MODE
}

# Merges secrets (kept while locked), .local and options into home- and trusted-gateways; macs stay out of the repo.
export def home [home_wired: string, trusted: string, ...gateways: string]: nothing -> nothing {
    assert ($home_wired in ["true" "false"]) $"home: home_wired is ($home_wired), which reads as false"
    assert ($gateways | all { $in =~ $HOME_LINE }) $"home: ($gateways | to nuon) are not home gateway lines"
    assert ($trusted | split row "," | where $it != "" | all { $in =~ $MAC }) $"home: ($trusted) is no list of macs"
    # they name the home to any local account that can read them
    assert ($PRIVATE_MODE =~ '^[0-7]00$') $"home: the gateway lists get mode ($PRIVATE_MODE)"

    let secret_gateways = $"($NM)/home-gateways.secret"
    let secret_trusted = $"($NM)/trusted-gateways.secret"
    let secret_ssids = $"($NM)/home-ssids.secret"

    secret-import home-gateways $HOME_LINE $secret_gateways "one '<mac> <gateway> <dhcp server>'" --nonempty

    # may be empty: every trusted network can be dropped again
    secret-import trusted-gateways $MAC $secret_trusted "one mac address"

    let wifi = system-secret wifi
    if ($wifi | path exists) {
        links-save $secret_ssids (open --raw $wifi | lines | each { split row "\t" | first } | where $it != "") --mode $PRIVATE_MODE
    }

    # ssids, one per line, as they are: neither case nor spaces are junk in one; kept while locked, like the lists above
    let trusted_wifi = system-secret trusted-wifi
    if ($trusted_wifi | path exists) {
        links-save $"($NM)/trusted-wifi" (open --raw $trusted_wifi | lines | where $it != "") --mode $PRIVATE_MODE
    }

    let local = lines-of $"($NM)/home-gateways.local" $HOME_LINE
    let want = (lines-of $secret_gateways $HOME_LINE) ++ $local ++ ($gateways | each { gateway-line }) | uniq
    links-save $"($NM)/home-gateways" $want --mode $PRIVATE_MODE
    let trusted_want = (lines-of $secret_trusted $MAC) ++ ($trusted | split row "," | where $it != "" | str lowercase) | uniq
    links-save $"($NM)/trusted-gateways" $trusted_want --mode $PRIVATE_MODE

    let ssids = file-lines $secret_ssids
    let profiles = ^nmcli -g UUID,TYPE connection show | lines | parse "{uuid}:{type}"
    let active = ^nmcli -g UUID connection show --active | lines

    for p in ($profiles | where type == 802-11-wireless) {
        let mac = ^nmcli -g 802-11-wireless.cloned-mac-address connection show $p.uuid | str trim

        if (^nmcli -g 802-11-wireless.ssid connection show $p.uuid | str trim) in $ssids and $mac != "permanent" {
            wifi-mac-permanent $p.uuid
            if $p.uuid in $active { ^nmcli connection up $p.uuid | ignore }
        }
    }

    if $home_wired == "true" {
        for p in ($profiles | where type == 802-3-ethernet) { ipv6-method-set $p.uuid auto }
    }

    let connected = ^nmcli -g DEVICE,STATE device | lines | parse "{dev}:{state}" | where state == connected | get dev
    let home_gateways = gateways-parse $want
    for dev in $connected { trusted-wifi-mac $dev $home_gateways $trusted_want $ssids }

    # 90 only on a newly trusted link: any other 90 up restarts tor and portmaster, undoing an open portal
    for link in $connected {
        ^$"($DISPATCHERS)/70-home-network" $link up

        # its routes and split dns follow a changed script now, not at the link's next lease
        if ($"($DISPATCHERS)/80-homelab-routes" | path exists) { ^$"($DISPATCHERS)/80-homelab-routes" $link up }

        if not ($LOCKDOWN_MARKER | path exists) or $link not-in (file-lines $TRUSTED_NETWORK) { continue }

        let uuid = ^nmcli -g GENERAL.CON-UUID device show $link | str trim
        with-env {CONNECTION_UUID: $uuid} { ^$"($DISPATCHERS)/90-anonymous-persona" $link up }
    }
}

# Puts a wifi profile on the hardware mac, with ipv6 back on.
def wifi-mac-permanent [uuid: string]: nothing -> nothing {
    # the hardware mac on every network of a name that matches more than one profile
    assert ($uuid =~ '(?i)^[0-9a-f-]{36}$') $"wifi-mac-permanent: ($uuid) is no profile's uuid"
    ^nmcli connection modify $uuid 802-11-wireless.cloned-mac-address permanent
    ipv6-method-set $uuid auto
}

# A wifi whose gateway 70-home-network would trust keeps the hardware mac (it needs it); untrusted gets random back.
def trusted-wifi-mac [dev: string, home: table, trusted_macs: list<string>, ssids: list<string>]: nothing -> nothing {
    let uuid = ^nmcli -g GENERAL.CON-UUID device show $dev | str trim
    if $uuid == "" or (^nmcli -g connection.type connection show $uuid | str trim) != "802-11-wireless" { return }

    let gateway = route-gateway (^ip -4 route show default dev $dev)
    if $gateway == null { return }

    let seen = link-seen $dev $gateway
    assert ($seen.gateway == $gateway) $"trusted-wifi-mac: judged by ($seen.gateway), not by ($dev)'s gateway"

    # no arp reply says nothing about the network: keep the mac it has
    if $seen.mac == "" { return }

    assert ("" not-in $ssids) "trusted-wifi-mac: a hidden network's empty name would count as home"
    let trusted = (link-tier $home $trusted_macs $seen) != $TIER_NONE
    let permanent = (^nmcli -g 802-11-wireless.cloned-mac-address connection show $uuid | str trim) == "permanent"
    let ssid = ^nmcli -g 802-11-wireless.ssid connection show $uuid | str trim

    if $trusted and not $permanent {
        wifi-mac-permanent $uuid
    } else if not $trusted and $permanent and $ssid not-in $ssids {
        ^nmcli connection modify $uuid 802-11-wireless.cloned-mac-address ""
    } else { return }

    ^nmcli connection up $uuid | ignore
}
