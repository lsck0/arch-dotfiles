#!/usr/bin/nu --no-config-file
# root half of scripts/toggles via pkexec; main takes no flag, not --wrapped: nu evals --flag=(expr) before main as root

use std/assert
const PERSONA_LOCKDOWN = "/run/persona-lockdown"
const WG_INTERFACE = "wg0"
const WG_CONFIG = "/etc/wireguard/wg0.conf"
const PERSONA_DISPATCHER = "/etc/NetworkManager/dispatcher.d/90-anonymous-persona"
const TRUSTED_NETWORK = "/run/trusted-network"
const HOME_NETWORK = "/run/home-network"
const TRUSTED_GATEWAYS = "/etc/NetworkManager/trusted-gateways"
# ssids trusted by their profile's password (home-network.nu, whose KEYED this repeats: the helper is installed alone)
const TRUSTED_WIFI = "/etc/NetworkManager/trusted-wifi"
const KEYED = [wpa-psk sae]
# a locally administered mac, as a phone's hotspot draws a new one each time
const MAC_RANDOM = '^[0-9a-f][26ae]:'
# the ssids of home profiles, which keep the hardware mac when a network is untrusted
const HOME_SSIDS = "/etc/NetworkManager/home-ssids.secret"
const MAC_PATTERN = '^([0-9a-f]{2}:){5}[0-9a-f]{2}$'
const UUID_PATTERN = '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
const PORTAL_UNIT = "persona-portal"
# one table for every login, a chain per caller uid in it: one login's verbs never flush or drop another's guard
const NFT_TABLE = "anonymous_socks"
# the caller's uid follows: with ten digits, iptables' longest chain name (28)
const PERSONA_CHAIN = "ANONSOCKS_PERSONA_"
const TLP_MODES = [balanced performance power-saver]
# toggle-charge.nu, until the next boot: fullcharge lifts the charge stop, setcharge restores the configured one
const TLP_CHARGE = [fullcharge setcharge]
const FIREWALL_STATES = [permissive default restrictive]
const PERSONA_TTLS = ["64" "128"]
const PORT_MAX = 65535
const NFT_LISTING_FRAME = '^(table .*\{|chain .*\{|type .*|\}|)$'
const POOL_SIZE_MAX = 999
const GUARD_STOP_UNITS = [portmaster.service tor-router.service]
const TOR_UNIT = "tor-router.service"
# the persona dispatcher's mark on a tor it started: its tor-off stops a marked tor, so a user's choice drops the mark
const DISPATCHER_TOR = "/run/persona-tor"
# its note of a user's tor it stopped for a portal window, to start again at the end; a route picked meanwhile drops it
const PORTAL_TOR = "/run/persona-portal-tor"
const CGROUP_ROOT = "/sys/fs/cgroup"
const APPROVAL_DIR = "@APPROVAL_DIR@"
const APPROVAL_MINUTES = "@APPROVAL_MINUTES@"
# ps reports the process age in whole seconds
const APPROVAL_MARGIN = 5sec
# socket-activated model servers, the socket first: on starts it, off stops every unit, or the next request starts it
# again; runtime only: llm/vllm and llm/ollama declare the socket enabled, so a disable here would be undone by the
# next apply
const MODEL_SERVERS = {
    vllm: [vllm.socket vllm-proxy.service vllm.service]
    ollama: [ollama.socket ollama.service]
}

def usage []: nothing -> nothing {
    print --stderr ([
        $"usage: toggle-root tlp ($TLP_MODES | append start | append $TLP_CHARGE | str join '|')"
        "       toggle-root wg up|down"
        "       toggle-root vllm|ollama|portal on|off"
        $"       toggle-root firewall ($FIREWALL_STATES | append raise-default | str join '|')"
        "       toggle-root trust on|off"
        "       toggle-root portmaster-restore|tor-start"
        "       toggle-root guard-stop UNIT..."
        "       toggle-root anonsocks VERB..."
    ] | str join "\n")
    exit 1
}

def die [msg: string]: nothing -> nothing {
    print --stderr $"toggle-root: ($msg)"
    exit 1
}

def caller-uid []: nothing -> string {
    let uid = $env.PKEXEC_UID? | default ""
    if $uid !~ '^[0-9]+$' { die "no PKEXEC_UID, run it through pkexec" }
    assert (($uid | str length) <= 10) $"caller-uid: ($uid) is no 32-bit uid, the chain names are sized for one"
    $uid
}

# Stamps 49-toggles.rules' lowering window: only an authenticated call starts one, a call it passed never extends it.
def approval-record []: nothing -> nothing {
    let uid = $env.PKEXEC_UID? | default ""
    if $uid !~ '^[0-9]+$' { return }
    let stamp = $APPROVAL_DIR | path join (^id -un $uid | str trim)
    let started = (date now) - ((^ps -o etimes= -p $nu.pid | str trim | into int) * 1sec)
    let window = ($APPROVAL_MINUTES | into int) * 1min

    if ($stamp | path exists) and (ls --directory $stamp | get 0.modified) + $window + $APPROVAL_MARGIN >= $started {
        return
    }

    ^install -d -m 755 $APPROVAL_DIR
    ^install -m 644 /dev/null $stamp
}

def anonsocks-slice []: nothing -> string {
    let uid = caller-uid
    let slice = $"user.slice/user-($uid).slice/user@($uid).service/anonsocks.slice"
    # nft's `socket cgroupv2 level 4` compares that many parts
    assert equal ($slice | split row "/" | length) 4 $"anonsocks-slice: the guard would never match ($slice)"
    $slice
}

# Keeps the guard of a running slice; cgroup.events, as the slice's own cgroup.procs is always empty.
def anonsocks-guard-release [what: string]: nothing -> nothing {
    let events = [$CGROUP_ROOT (anonsocks-slice) cgroup.events] | path join
    assert ($events | str starts-with $"($CGROUP_ROOT)/user.slice/") $"anonsocks: ($events) is no login's cgroup"
    if ($events | path exists) and "populated 0" not-in (open --raw $events | lines) {
        die $"anonsocks.slice still runs something, ($what)"
    }
}

def persona-chain []: nothing -> string {
    let chain = $"($PERSONA_CHAIN)(caller-uid)"
    assert (($chain | str length) <= 28) $"persona-chain: iptables refuses a name as long as ($chain)"
    $chain
}

def persona-off []: nothing -> nothing {
    let chain = persona-chain
    for ipt in [iptables ip6tables] {
        # the cgroup is gone once tor stops, so the jump is found by its chain, the target that ends the rule
        let jumps = ^$ipt -t mangle -S POSTROUTING | complete | get stdout | lines | where ($it | str ends-with $" -j ($chain)")

        for rule in $jumps {
            let rule_args = $rule | str replace "-A" "-D" | split row " " | str trim --char '"'
            try { ^$ipt -t mangle ...$rule_args } catch { print --stderr $"toggle-root: ($ipt) could not delete: ($rule)" }
        }

        ^$ipt -t mangle -F $chain | complete
        ^$ipt -t mangle -X $chain | complete
    }
}

# Takes no link from the caller: the dispatcher's own idea of foreign, the connected physical links not trusted.
def portal [direction: string]: nothing -> nothing {
    if not ($PERSONA_DISPATCHER | path exists) { die "no persona dispatcher" }
    match $direction {
        on => {
            let trusted = if ($TRUSTED_NETWORK | path exists) { open --raw $TRUSTED_NETWORK | lines } else { [] }

            let links = ^nmcli -t -f DEVICE,STATE device | lines | parse --regex '^(?<dev>[^:]*):(?<state>.*)$'
                | where {|l| $l.state == connected and $l.dev not-in $trusted }
                | where {|l| $"/sys/class/net/($l.dev)/device" | path exists }

            if ($links | is-empty) { die "no foreign link to open a portal on" }
            for link in $links {
                let run = ^$PERSONA_DISPATCHER $link.dev portal | complete
                if $run.exit_code != 0 { die ($run.stderr | str trim | lines | last 1 | append "no portal window" | first) }
            }
        }
        # the timer's service is the dispatcher's own portal-end, with the link's search domains it saved
        off => {
            let timers = ^systemctl list-units --type timer --state active --plain --no-legend $"($PORTAL_UNIT)-*.timer"
                | lines | parse --regex '^(?<unit>\S+)\.timer' | get unit
            assert ($timers | all { str starts-with $"($PORTAL_UNIT)-" }) "portal: a timer that is no portal's would be ended"
            for unit in $timers {
                ^systemctl start $"($unit).service"
                ^systemctl stop $"($unit).timer"
            }
        }
        _ => { usage }
    }
}

# The default route's physical link and its gateway's mac, read here: the caller names neither.
def uplink []: nothing -> record<dev: string, mac: string> {
    let route = ^ip -j -4 route show default | from json
        | where {|r| $r.gateway? != null and ($"/sys/class/net/($r.dev)/device" | path exists) }
        | sort-by {|r| $r.metric? | default 0 } | get --optional 0
    if $route == null { die "no wired or wifi link with a gateway" }

    let known = ^ip -j neigh show $route.gateway dev $route.dev | from json | get --optional 0.lladdr
    # not asked yet, or long ago; arp sits below the firewall that holds a foreign link
    let mac = if $known != null { $known } else {
        ^arping -c1 -w2 -I $route.dev $route.gateway | complete | get stdout
        | parse --regex 'reply from \S+ \[(?<mac>[0-9A-Fa-f:]+)\]' | get --optional 0.mac | default ""
    } | str lowercase
    if $mac !~ $MAC_PATTERN { die $"($route.dev)'s gateway answered no mac" }

    {dev: $route.dev, mac: $mac}
}

def lines-of [file: path]: nothing -> list<string> {
    if not ($file | path exists) { return [] }
    open --raw $file | lines | str trim | where $it != ""
}

# A list the dispatcher reads, renamed in whole, so it never sees half of it.
def trusted-save [file: path, entries: list<string>]: nothing -> nothing {
    assert ($file in [$TRUSTED_GATEWAYS $TRUSTED_WIFI]) $"trust: ($file) is no trust list"
    assert ($file != $TRUSTED_GATEWAYS or ($entries | all { $in =~ $MAC_PATTERN })) $"trust: ($entries | str join ' ') are not all macs"
    assert ($entries | all { $in != "" and $in !~ "\n" }) "trust: a blank entry would trust every hidden network"
    let new = $"($file).new"
    ^install -m 600 /dev/null $new
    $entries | each { $"($in)\n" } | str join | save --force $new
    ^mv --force $new $file
}

# Ssids as they are: neither case nor spaces are junk in one.
def wifi-listed []: nothing -> list<string> {
    if ($TRUSTED_WIFI | path exists) { open --raw $TRUSTED_WIFI | lines | where $it != "" } else { [] }
}

# The ssid of a profile whose password vouches for the network, null for an open, an enterprise or a wired one.
def keyed-ssid [uuid: string]: nothing -> any {
    assert ($uuid =~ $UUID_PATTERN) $"trust: ($uuid) is no connection"
    let profile = ^nmcli --escape no -g 802-11-wireless.ssid,802-11-wireless-security.key-mgmt connection show $uuid | complete | get stdout | lines
    if ($profile | length) == 2 and $profile.0 != "" and $profile.1 in $KEYED { $profile.0 }
}

# Trusts or forgets the default route's gateway now, as the next `dot apply` would: the list gets its mac, a wifi
# profile the hardware mac (random again once forgotten, unless it is a home ssid), and the link is rejoined, so
# NetworkManager runs every dispatcher as on any join. A gateway with a random mac behind a wifi password, a phone's
# hotspot, is listed by its ssid instead: its mac is another one tomorrow. Persisting the choice is the caller's.
def trust [direction: string]: nothing -> nothing {
    if $direction not-in [on off] { usage }
    let link = uplink
    if $link.dev in (lines-of $HOME_NETWORK) { die $"($link.dev) is home, set by home_gateways" }

    let uuid = ^nmcli -g GENERAL.CON-UUID device show $link.dev | str trim
    if $uuid !~ $UUID_PATTERN { die $"($link.dev) has no connection to rejoin" }

    let wifi = (^nmcli -g connection.type connection show $uuid | str trim) == "802-11-wireless"
    let ssid = if $wifi { keyed-ssid $uuid }
    let hotspot = $ssid != null and $link.mac =~ $MAC_RANDOM
    let macs = lines-of $TRUSTED_GATEWAYS
    let ssids = wifi-listed

    if $direction == off {
        trusted-save $TRUSTED_GATEWAYS ($macs | where $it != $link.mac)
        if $ssid in $ssids { trusted-save $TRUSTED_WIFI ($ssids | where $it != $ssid) }
    } else if $hotspot {
        trusted-save $TRUSTED_WIFI ($ssids | append $ssid | uniq)
    } else {
        trusted-save $TRUSTED_GATEWAYS ($macs | append $link.mac | uniq)
    }

    if $wifi {
        if $direction == on {
            if not $hotspot { ^nmcli connection modify $uuid 802-11-wireless.cloned-mac-address permanent }
            # a link that was foreign had ipv6 taken from it; trusted, it gets it back
            if (^nmcli -g ipv6.method connection show $uuid | str trim) == disabled { ^nmcli connection modify $uuid ipv6.method auto }
        } else if (^nmcli -g 802-11-wireless.ssid connection show $uuid | str trim) not-in (lines-of $HOME_SSIDS) {
            ^nmcli connection modify $uuid 802-11-wireless.cloned-mac-address ""
        }
    }

    ^nmcli connection up $uuid
    if $direction == on { approval-record }
}

# The caller's own chain of the table: egress (the slice's guard) or out (the rate cap).
def anonsocks-chain [kind: string]: nothing -> string {
    assert ($kind in [egress out]) $"anonsocks: nothing removes a ($kind) chain"
    $"($kind)_(caller-uid)"
}

# Replaces the caller's chain with these rules in one nft transaction.
def anonsocks-chain-load [chain: string, rules: list<string>]: nothing -> nothing {
    assert ($chain | str ends-with $"_(caller-uid)") $"anonsocks: ($chain) is another login's"
    # an empty chain accepts everything
    assert ($rules | is-not-empty) $"anonsocks: ($chain) would guard nothing"
    assert not ($rules | any { $in =~ '[\n{};]' }) $"anonsocks: a rule for ($chain) that ends the chain and goes on as root"
    $"add table inet ($NFT_TABLE)
add chain inet ($NFT_TABLE) ($chain) { type filter hook output priority 0 ; policy accept ; }
flush chain inet ($NFT_TABLE) ($chain)
table inet ($NFT_TABLE) {
    chain ($chain) {
        type filter hook output priority 0; policy accept;
($rules | each { $"        ($in)" } | str join "\n")
    }
}
" | ^nft -f -
}

# Whether an `out` listing holds exactly this cap; nft prints a one-port range as the port and adds its default burst.
export def anonsocks-rate-cap-loaded [listing: string, port: int, last: int, rate: int]: nothing -> bool {
    assert ($port >= 1) $"anonsocks: a cap from port ($port)"
    assert ($last >= $port) $"anonsocks: a cap from ($port) down to ($last)"
    assert ($rate >= 1) $"anonsocks: a cap of ($rate) refuses every connection"
    assert not ("oif \"lo\" accept" =~ $NFT_LISTING_FRAME) "anonsocks: a rule beside the cap would be read as part of the listing"
    let rules = $listing | lines | str trim | where { $in !~ $NFT_LISTING_FRAME } | str replace --regex ' burst \d+ packets' ""
    let dport = if $last == $port { $port } else { $"($port)-($last)" }
    $rules == [$"oif \"lo\" tcp dport ($dport) ct state new limit rate over ($rate)/second drop"]
}

def anonsocks [args: list<string>]: nothing -> nothing {
    match [($args | length) ($args.0? | default "")] {
        [4, "rate-on"] => {
            if ($args | skip 1 | any { $in !~ '^[0-9]{1,6}$' }) { usage }
            let port = $args.1 | into int
            let pool = $args.2 | into int
            let rate = $args.3 | into int
            let last = $port + $pool - 1

            if not ($port >= 1 and $pool in 1..$POOL_SIZE_MAX and $last <= $PORT_MAX and $rate >= 1) { usage }
            # the numbers are the caller's, so they set a cap but never replace one over a running slice
            let chain = anonsocks-chain out
            let loaded = ^nft list chain inet $NFT_TABLE $chain | complete

            if $loaded.exit_code == 0 {
                # the same cap again is no change: a refusal here makes anonymous-socks-up tear the slice down
                if (anonsocks-rate-cap-loaded $loaded.stdout $port $last $rate) { return }
                anonsocks-guard-release "its rate cap stays as it is"
            }

            anonsocks-chain-load $chain [$"oif \"lo\" tcp dport ($port)-($last) ct state new limit rate over ($rate)/second drop"]
        }
        [1, "egress-on"] => {
            let slice = anonsocks-slice
            let chain = anonsocks-chain egress

            anonsocks-chain-load $chain [
                $"socket cgroupv2 level 4 \"($slice)\" oif != \"lo\" reject"
                # redirected to lo, e.g. portmaster's dns, the lookup still leaves in the clear
                $"socket cgroupv2 level 4 \"($slice)\" ct status dnat reject"
            ]
        }
        [1, "nft-off"] => {
            anonsocks-guard-release "its netfilter guard stays"
            for kind in [egress out] { ^nft delete chain inet $NFT_TABLE (anonsocks-chain $kind) | complete | ignore }
            # the table goes with the last login's chains
            let left = ^nft list table inet $NFT_TABLE | complete

            if $left.exit_code == 0 and not ($left.stdout | lines | any { $in =~ '^\s*chain ' }) {
                ^nft delete table inet $NFT_TABLE | complete | ignore
            }
        }
        [3, "persona-on"] => {
            let ttl = $args.1
            let cgroup = $args.2
            let uid = caller-uid
            let cgroup_pattern = $'^user\.slice/user-($uid)\.slice/user@($uid)\.service/[A-Za-z0-9@._/-]+$'

            if $ttl not-in $PERSONA_TTLS or $cgroup !~ $cgroup_pattern or ($cgroup | str contains "..") { usage }
            persona-off
            let chain = persona-chain

            for ipt in [iptables ip6tables] {
                if (^$ipt -t mangle -N $chain | complete).exit_code != 0 { ^$ipt -t mangle -F $chain }
                let hop_limit = if $ipt == iptables { [TTL --ttl-set] } else { [HL --hl-set] }
                ^$ipt -t mangle -A $chain -j ...$hop_limit $ttl

                try {
                    ^$ipt -t mangle -A POSTROUTING -m cgroup --path $cgroup -j $chain
                } catch {
                    print --stderr $"toggle-root: ($ipt) persona jump failed, tor runs without it"
                }
            }
        }
        [1, "persona-off"] => { persona-off }
        _ => { usage }
    }
}

# Lets the persona dispatcher decide portmaster, as on every link event.
def portmaster-decide []: nothing -> nothing {
    if ($PERSONA_DISPATCHER | path exists) {
        ^$PERSONA_DISPATCHER "" portmaster
    } else {
        print --stderr "toggle-root: no persona dispatcher, portmaster left as it is"
    }
}

# Starts the state's ruleset; null, or why it did not load. The swap has stopped the other unit by then, so a failed load
# falls back to lockdown, and lockdown's own to the inbound rules that ran before.
export def firewall-start [state: string]: nothing -> oneof<nothing, string> {
    assert ($state in [default restrictive]) $"firewall-start: ($state) does not raise it"
    let unit = if $state == default { "fw-inbound.service" } else { "fw-lockdown.service" }
    let other = if $state == default { "fw-lockdown.service" } else { "fw-inbound.service" }
    let other_ran = (^systemctl is-active --quiet $other | complete).exit_code == 0

    let run = ^systemctl start $unit | complete
    if $run.exit_code == 0 { return null }

    let held = ($state == default or $other_ran) and (^systemctl start $other | complete).exit_code == 0
    $"($unit) did not load, (if $held { $'($other) holds' } else { 'no ruleset replaced it' }): ($run.stderr | str trim)"
}

def firewall-raise [state: string]: nothing -> nothing {
    let failure = firewall-start $state
    portmaster-decide
    if $failure != null { die $failure }
}

# What the verbs rest on, all of it before the first command runs as root.
def constants-check []: nothing -> nothing {
    assert ($TOR_UNIT in $GUARD_STOP_UNITS) "toggle-root: tor-start starts what guard-stop cannot stop"
    assert ($GUARD_STOP_UNITS | all { str ends-with .service }) "toggle-root: guard-stop takes whole services only"
    assert ("fw-lockdown.service" not-in $GUARD_STOP_UNITS) "toggle-root: guard-stop would lower the firewall unasked"
    assert equal ($WG_CONFIG | path parse | get stem) $WG_INTERFACE "toggle-root: wg-quick brings up another interface than checked"
    assert not ($TLP_MODES | any { $in in $TLP_CHARGE }) "toggle-root: a power mode that is a charge verb too"
    assert ("start" not-in ($TLP_MODES ++ $TLP_CHARGE)) "toggle-root: tlp start runs without output, a mode would lose its own"
    assert ("raise-default" not-in $FIREWALL_STATES) "toggle-root: raise-default would skip its check for restrictive"
    assert ($MODEL_SERVERS | values | all { $in.0 | str ends-with .socket }) "toggle-root: a model server is started by its socket"
    let verbs = [tlp wg firewall portal guard-stop anonsocks trust]
    assert ($MODEL_SERVERS | columns | all { $in not-in $verbs }) "toggle-root: a model server hides a verb"
    assert equal ($MODEL_SERVERS | values | flatten | uniq --repeated) [] "toggle-root: one model server's off would stop another"
    assert ($PERSONA_TTLS | all { ($in | into int) in 1..255 }) "toggle-root: a ttl is one byte"
    assert ($POOL_SIZE_MAX < $PORT_MAX) "toggle-root: a port pool larger than the ports"
    assert ([$DISPATCHER_TOR $PERSONA_LOCKDOWN $PORTAL_TOR] | all { str starts-with /run/ }) "toggle-root: a mark that outlives the boot it describes"
    assert ($DISPATCHER_TOR != $PERSONA_LOCKDOWN) "toggle-root: dropping one mark would drop the other"
    assert ($TRUSTED_NETWORK | str starts-with /run/) "toggle-root: the last boot's links would still count as trusted"
    # ps rounds down to a second, so a shorter margin lets a call extend its own window
    assert ($APPROVAL_MARGIN > 1sec) "toggle-root: an approval would never end"
    assert ($PORTAL_UNIT =~ '^[a-z-]+$') "toggle-root: a wildcard in the portal's unit would end other timers"
    # the kernel's IFNAMSIZ
    assert (($WG_INTERFACE | str length) <= 15) $"toggle-root: no link can be named ($WG_INTERFACE)"
}

def main [...args: string] {
    constants-check
    match [($args | length) ($args.0? | default "")] {
        [2, "tlp"] => {
            let mode = $args.1
            if (which tlp | is-empty) { die "tlp is not installed" }

            if $mode in $TLP_MODES {
                ^tlp $mode
            } else if $mode == start {
                ^tlp start o> /dev/null
            } else if $mode in $TLP_CHARGE {
                # every battery: fullcharge lifts the stop to the vendor's full, setcharge puts tlp.conf's back
                ^tlp $mode
            } else {
                usage
            }
        }
        [2, "wg"] => {
            if not ($WG_CONFIG | path exists) or (which wg-quick | is-empty) { die $"no ($WG_INTERFACE) configured" }
            let direction = $args.1
            if $direction not-in [up down] { usage }
            ^wg-quick $direction $WG_INTERFACE
            # wg-quick sets the fwmark a step after the first handshake left unmarked: tor-router redirected that flow
            # into tor and conntrack keeps the redirect for every retry. A new source port is a new flow, marked from
            # its first packet.
            if $direction == up and (^systemctl is-active --quiet $TOR_UNIT | complete).exit_code == 0 {
                ^wg set $WG_INTERFACE listen-port 0
            }
            # NetworkManager may not dispatch a link wg-quick made
            if ($PERSONA_DISPATCHER | path exists) {
                try { ^$PERSONA_DISPATCHER $WG_INTERFACE $direction } catch {|e|
                    print --stderr $"toggle-root: persona dispatcher on ($WG_INTERFACE) ($direction): ($e.msg)"
                }
            }
        }
        [2, $server] if $server in $MODEL_SERVERS => {
            let units = $MODEL_SERVERS | get $server

            match $args.1 {
                on => { ^systemctl start $units.0 }
                off => { ^systemctl stop ...$units }
                _ => { usage }
            }
        }
        # permissive to default only tightens, so the rule never asks for it: from restrictive it would lower
        [2, "firewall"] if $args.1 == raise-default => {
            if (^systemctl is-active --quiet fw-lockdown.service | complete).exit_code == 0 {
                die "restrictive is active, default would lower it"
            }
            firewall-raise default
        }
        # one call per switch, so 49-toggles.rules asks once; portmaster stays off under a live protonvpn tunnel
        [2, "firewall"] => {
            let state = $args.1
            if $state not-in $FIREWALL_STATES { usage }

            if $state == permissive {
                ^systemctl stop fw-inbound.service fw-lockdown.service portmaster.service
                # a failed load left the table without a unit to stop
                ^nft destroy table inet fw
            } else {
                firewall-raise $state
            }

            # the admin chose, so the dispatcher's lockdown marker no longer holds the link
            rm --force $PERSONA_LOCKDOWN
            if $state != restrictive { approval-record }
        }
        [2, "trust"] => { trust $args.1 }
        [1, "portmaster-restore"] => { portmaster-decide }
        [2, "portal"] => {
            portal $args.1
            if $args.1 == on { approval-record }
        }
        # what a route change lowers, in one call
        [_, "guard-stop"] => {
            let units = $args | skip 1
            if ($units | is-empty) or ($units | any { $in not-in $GUARD_STOP_UNITS }) { usage }
            ^systemctl stop ...$units
            if $TOR_UNIT in $units { rm --force $DISPATCHER_TOR $PORTAL_TOR }
            approval-record
        }
        # the user's tor: unmarked, so the dispatcher's tor-off on a trusted link leaves it running
        [1, "tor-start"] => {
            rm --force $DISPATCHER_TOR $PORTAL_TOR
            ^systemctl start $TOR_UNIT
        }
        [_, "anonsocks"] => { anonsocks ($args | skip 1) }
        _ => { usage }
    }
}
