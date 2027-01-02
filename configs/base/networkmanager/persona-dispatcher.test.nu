#!/usr/bin/env -S nu --no-config-file
# The units each event starts and stops per untrusted_policy and trust; a missing or unknown policy is lockdown-tor.

use std/assert
use test/dispatcher.nu [dispatcher-stage dispatcher-calls]

const LIB = path self ../../../scripts/lib
const IFACE = "eth9"
const STUBS = [systemctl sysctl nmcli resolvectl ip nft systemd-run]
# the dispatcher's own paths, each moved under the scratch dir; one gone from the source fails the test
const MOVED = [
    /run/home-network /run/trusted-network /run/persona-lockdown /run/persona-tor /run/persona-foreign
    /run/persona-portal /run/persona-portal-tor /usr/local/bin/tor-router
    /usr/bin/tor /etc/NetworkManager/vm-guest /etc/NetworkManager/untrusted-policy
    /etc/systemd/system/dotfiles-stage.service /etc/NetworkManager/portal-seconds /etc/NetworkManager/homelab.env
]
const LOCKDOWN = [fw-egress.service fw-lockdown.service tor-router.service]
# the link's dhcp search domains as resolvectl prints them, which a portal window saves for its end
const DOMAINS = [lab.example "~lan.example"]
const UUID = "test-uuid"
const TOR_UNIT = "tor-router.service"
const PORTMASTER_UNIT = "portmaster.service"
const TIMER = "persona-portal-eth9.timer"

# Without dir/units and dir/links nothing is up and nothing starts; with them systemctl and systemd-run keep the units
# as files. nmcli has the one link connected, resolvectl its domains in dir/domains; dir/fail/<program> fails the calls
# matching its pattern.
def stage [dir: path]: nothing -> path {
    let bodies = {
        systemctl: '
verb=$1; shift
for u; do case $u in -*) continue ;; esac
  case $verb in
    is-active) [ -e "$D/units/$u" ] && exit 0 ;;
    start) [ -d "$D/units" ] && touch "$D/units/$u" ;;
    stop) rm -f "$D/units/$u" ;;
  esac
done
[ $verb != is-active ] || exit 3'
        systemd-run: '[ ! -d "$D/units" ] || for a; do case $a in --unit=*) touch "$D/units/${a#--unit=}.timer" ;; esac; done'
        ip: '[ "$1 $2" = "link show" ] && [ -e "$D/links/$3" ]'
        nmcli: ('case "$1 $2" in "-t -f") echo "ethernet:connected:@IFACE@" ;; "-g GENERAL.CON-UUID") echo "@UUID@" ;; esac'
            | str replace @IFACE@ $IFACE | str replace @UUID@ $UUID)
        resolvectl: '
case "$1 $2 $#" in
  "dns wg0 2") echo "Link 9: 192.0.2.1" ;;
  "domain @IFACE@ 2") echo "Link 2 (@IFACE@): $(cat "$D/domains")" ;;
  "domain @IFACE@ "*) shift 2; echo "$*" > "$D/domains" ;;
esac'
    }

    let stubs = $STUBS | each {|s|
        let fail = 'D=@DIR@
if [ -f "$D/fail/@NAME@" ] && echo "$*" | grep -Eq -- "$(cat "$D/fail/@NAME@")"; then exit 1; fi
' | str replace @DIR@ $dir | str replace --all @NAME@ $s
        {$s: ($fail + ($bodies | get --optional $s | default "" | str replace --all @IFACE@ $IFACE))}
    } | into record
    let script = dispatcher-stage $dir persona-dispatcher.nu $IFACE $MOVED $stubs

    let root = $dir | path join root
    mkdir ($root | path join usr bin) ($root | path join usr local bin)
    touch ($root | path join usr bin tor) ($root | path join usr local bin tor-router)

    $script
}

# One run of the dispatcher on whatever state the scratch dirs hold.
def dispatch [dir: path, script: path, args: list<string>, extra_env: record = {}]: nothing -> record {
    assert ($args | is-not-empty) "dispatch: no event"
    assert ($dir | path join bin systemctl | path exists) "dispatch: the real systemctl would run"
    rm --force ($dir | path join calls)
    with-env ({PATH: ([($dir | path join bin)] ++ $env.PATH), CONNECTION_UUID: $UUID} | merge $extra_env) {
        ^nu --no-config-file -I $LIB $script ...$args | complete
    }
}

# The calls one event made (an `up` of IFACE unless args say otherwise), from a lockdown marker as at boot.
def event [dir: path, script: path, policy: any, trusted: bool, args: list<string> = [], extra_env: record = {}]: nothing -> list<string> {
    let root = $dir | path join root

    ($DOMAINS | str join " ") | save --force ($dir | path join domains)
    rm --force ($root | path join run persona-tor) ($root | path join etc NetworkManager untrusted-policy)
    touch ($root | path join run persona-lockdown)
    if $policy != null { $"($policy)\n" | save --force ($root | path join etc NetworkManager untrusted-policy) }
    (if $trusted { $"($IFACE)\n" } else { "" }) | save --force ($root | path join run trusted-network)

    let r = dispatch $dir $script (if ($args | is-empty) { [$IFACE up] } else { $args }) $extra_env
    assert equal $r.exit_code 0 $"dispatcher failed \(policy ($policy), trusted ($trusted)\): ($r.stderr)"
    dispatcher-calls $dir
}

# The units a verb named, flags dropped, sorted.
def units [calls: list<string>, verb: string]: nothing -> list<string> {
    $calls | where ($it | str starts-with $"systemctl ($verb) ") | each { split row " " | skip 2 } | flatten
    | where not ($it | str starts-with "-") | sort
}

def run-file [dir: path, name: string]: nothing -> path { $dir | path join root run $name }

def unit-up [dir: path, unit: string]: nothing -> bool { $dir | path join units $unit | path exists }

# A foreign wifi under lockdown-tor with a portal window just opened, over the dispatcher's tor or (--chosen) mine.
def window-open [dir: path, script: path, --chosen]: nothing -> nothing {
    let root = $dir | path join root
    let run = $root | path join run
    rm --recursive --force ($dir | path join units) ($dir | path join links) ($dir | path join fail) $run
    mkdir ($dir | path join units) ($dir | path join links) ($dir | path join fail) $run ($root | path join sys class net $IFACE wireless)
    "lockdown-tor\n" | save --force ($root | path join etc NetworkManager untrusted-policy)
    ($DOMAINS | str join " ") | save --force ($dir | path join domains)
    for unit in [fw-egress.service fw-lockdown.service $TOR_UNIT $PORTMASTER_UNIT] { touch ($dir | path join units $unit) }
    for marker in ([persona-lockdown persona-foreign] ++ (if $chosen { [] } else { [persona-tor] })) { touch (run-file $dir $marker) }

    let r = dispatch $dir $script [$IFACE portal]
    assert equal $r.exit_code 0 $"portal: ($r.stderr)"
    assert (unit-up $dir $TIMER) "portal: nothing ends the window"
    held $dir "portal"
}

# The window stands: tor and portmaster off, the link's own resolver asked for every name.
def held [dir: path, what: string]: nothing -> nothing {
    for unit in [$TOR_UNIT $PORTMASTER_UNIT] { assert not (unit-up $dir $unit) $"($what): ($unit) runs in an open window" }
    assert equal (open --raw ($dir | path join domains) | str trim) "~." $"($what): the portal's names"
    assert (run-file $dir $"persona-portal/($IFACE).json" | path exists) $"($what): the window's record is gone"
}

# All of it is back: tor, portmaster, the link's dns, the kill switch without a portal link, no record left.
def ended [dir: path, what: string]: nothing -> nothing {
    let calls = dispatcher-calls $dir
    for unit in [$TOR_UNIT $PORTMASTER_UNIT fw-egress.service fw-lockdown.service] {
        assert (unit-up $dir $unit) $"($what): ($unit) is not back: ($calls | to nuon)"
    }
    assert equal (open --raw ($dir | path join domains) | str trim) "" $"($what): names still go to the foreign resolver"
    assert ($"nft delete element inet fw_egress portal { ($IFACE) }" in $calls) $"($what): fw_egress keeps the window"
    assert ($"resolvectl dnsovertls ($IFACE) no" not-in $calls or (unit-up $dir $PORTMASTER_UNIT)) $"($what): dot stays off"
    assert not (run-file $dir $"persona-portal/($IFACE).json" | path exists) $"($what): the window's record stays"
}

def portal-cases [dir: path, script: path]: nothing -> nothing {
    let record = run-file $dir $"persona-portal/($IFACE).json"

    window-open $dir $script
    let calls = dispatcher-calls $dir
    assert ("systemctl try-restart --no-block systemd-timesyncd.service" in $calls) $"portal: time sync waits: ($calls | to nuon)"
    let argv = $calls | where { str starts-with "systemd-run " } | get --optional 0 | default ""
    assert ($argv | str ends-with $" ($IFACE) portal-end") $"portal: domain words in argv: ($argv)"
    assert equal (open $record | get domains) $DOMAINS "portal: saved domains"

    # nothing but its end undoes the window; the wifi rejoining its own network is an event like the others
    touch ($dir | path join links proton0)
    for event in [
        ["" portmaster] ["" tor-arrived] ["" dns-change] [pvpnksintrf0 down] [veth12 down] [$IFACE down] [$IFACE up]
        [$IFACE dhcp4-change] [wg0 down] [proton0 down]
    ] {
        if $event.0 == proton0 { rm ($dir | path join links proton0) }
        # NM's push with the event
        if $event in [[$IFACE up] [$IFACE dhcp4-change] ["" dns-change]] { "lab.example" | save --force ($dir | path join domains) }
        let r = dispatch $dir $script $event
        assert equal $r.exit_code 0 $"($event | str join ' ') in a window: ($r.stderr)"
        held $dir ($event | str join " ")
    }

    # a second foreign link beside it stays on fw_egress alone, and loses its dhcp domains as ever
    mkdir ($dir | path join root sys class net eth7 device)
    dispatch $dir $script [eth7 up] | ignore
    held $dir "eth7 up"
    assert ("resolvectl domain eth7 " in (dispatcher-calls $dir)) "eth7 up: its dhcp domains stay beside a portal"
    rm --recursive ($dir | path join root sys class net eth7)

    let edit = {|change| open $record | merge $change | to json --raw | save --force $record }
    let ends = [
        [what before event extra_env];
        ["its end" {|| } [$IFACE portal-end] {}]
        ["its timer gone" {|| rm ($dir | path join units $TIMER) } [veth12 down] {}]
        ["slept past its end" {|| do $edit {until: 1} } [$IFACE up] {}]
        ["an end cut short" {|| do $edit {until: 0} } ["" portmaster] {}]
        ["a record cut short" {|| "{" | save --force $record } [veth12 down] {}]
        ["another wifi" {|| } [$IFACE up] {CONNECTION_UUID: other-uuid}]
        ["a cable plugged in again" {|| do $edit {uuid: ""} } [$IFACE up] {}]
    ]
    for c in $ends {
        window-open $dir $script
        do $c.before
        let r = dispatch $dir $script $c.event $c.extra_env
        assert equal $r.exit_code 0 $"($c.what): ($r.stderr)"
        ended $dir $c.what
    }

    # trusted during the window: the saved domains are back, unless NM pushed the link's own meanwhile
    for current in ["~." "home.example"] {
        window-open $dir $script
        $"($IFACE)\n" | save --force (run-file $dir trusted-network)
        $current | save --force ($dir | path join domains)
        dispatch $dir $script [$IFACE portal-end] | ignore
        let want = if $current == "~." { $DOMAINS | str join " " } else { $current }
        assert equal (open --raw ($dir | path join domains) | str trim) $want $"trusted portal end over ($current)"
    }
}

# A tor route I chose carries no marker: a window stops it all the same and its end starts it again, still mine.
def portal-tor-cases [dir: path, script: path]: nothing -> nothing {
    let mine = {|what|
        assert (unit-up $dir $TOR_UNIT) $"($what): my tor route did not come back"
        assert not (run-file $dir persona-tor | path exists) $"($what): my tor came back as the dispatcher's"
        assert not (run-file $dir persona-portal-tor | path exists) $"($what): the note of it stays"
    }

    window-open $dir $script --chosen
    dispatch $dir $script [$IFACE portal-end] | ignore
    do $mine "portal end"
    ended $dir "portal end over my tor"

    # only fw_egress held the rest while tor was off: a trusted link, which it lets out, ends the window
    window-open $dir $script --chosen
    "eth8\n" | save --force (run-file $dir trusted-network)
    dispatch $dir $script [veth12 down] | ignore
    do $mine "a trusted link beside the window"

    # two windows: the first end leaves the other alone
    window-open $dir $script --chosen
    open (run-file $dir $"persona-portal/($IFACE).json") | to json | save (run-file $dir persona-portal/eth8.json)
    touch ($dir | path join units persona-portal-eth8.timer)
    dispatch $dir $script [$IFACE portal-end] | ignore
    assert not (unit-up $dir $TOR_UNIT) "the first of two windows started tor under the second"
    rm ($dir | path join units persona-portal-eth8.timer)
    dispatch $dir $script ["" portmaster] | ignore
    do $mine "the second window's end"

    # a start that fails is tried again
    window-open $dir $script --chosen
    "^start --no-block tor-router" | save ($dir | path join fail systemctl)
    let r = dispatch $dir $script [$IFACE portal-end]
    assert ($r.stderr | str contains "did not come back") $"a failed tor start says nothing: ($r.stderr)"
    rm ($dir | path join fail systemctl)
    dispatch $dir $script [veth12 down] | ignore
    do $mine "after a failed start"

    # without fw_egress, or with a trusted link up, tor alone holds the other traffic: refused, nothing touched
    let refusals = [
        [what file text];
        ["no kill switch" ($dir | path join fail nft) "^list table"]
        ["a trusted link" (run-file $dir trusted-network) "eth8\n"]
    ]
    for c in $refusals {
        window-open $dir $script --chosen
        dispatch $dir $script [$IFACE portal-end] | ignore
        $c.text | save --force $c.file
        let r = dispatch $dir $script [$IFACE portal]
        assert equal $r.exit_code 1 $"($c.what): a portal over my tor was not refused"
        assert ($r.stderr | str contains "switch to Direct first") $"($c.what): refused with ($r.stderr)"
        assert (unit-up $dir $TOR_UNIT) $"($c.what): my tor was stopped"
        assert not (dispatcher-calls $dir | any { str starts-with "nft add element" }) $"($c.what): fw_egress was opened"
    }
}

# Under proton a home link asks the lab's resolver for the lab's names, set so that no other name ever goes there.
def home-dns-cases [dir: path, script: path]: nothing -> nothing {
    let lab = $dir | path join root etc NetworkManager homelab.env
    let run = $dir | path join root run
    let asks = $"resolvectl dns ($IFACE) 192.0.2.53"
    let held_to = ["default-route eth9 no" "domain eth9 ~lab.example" "dnsovertls eth9 no"] | each { $"resolvectl ($in)" }
    rm --recursive --force ($dir | path join units) ($dir | path join fail) $run
    mkdir ($dir | path join links) ($dir | path join fail) $run
    "HOMELAB_DNS=192.0.2.53\nHOMELAB_DOMAIN=lab.example\n" | save --force $lab
    touch ($dir | path join links proton0)
    $"($IFACE)\n" | save ($run | path join trusted-network)

    dispatch $dir $script [proton0 up] | ignore
    assert ($asks not-in (dispatcher-calls $dir)) "a trusted network that is not home is asked for the lab's names"

    $"($IFACE)\n" | save ($run | path join home-network)
    # NM withholds the link's dns again with each push of its own
    for event in [[proton0 up] ["" dns-change]] {
        dispatch $dir $script $event | ignore
        let calls = dispatcher-calls $dir | where { $in =~ $"^resolvectl \\S+ ($IFACE) " }
        assert equal $calls ($held_to ++ [$asks]) $"home under proton, ($event | str join ' ')"
    }

    for part in ["^default-route" "^domain" "^dnsovertls"] {
        $part | save --force ($dir | path join fail resolvectl)
        let r = dispatch $dir $script [proton0 up]
        assert ($asks not-in (dispatcher-calls $dir)) $"($part) failed and the home link still got its resolver"
        assert ($r.stderr | str contains "home-dns") $"($part) failed without a word"
    }
    rm ($dir | path join fail resolvectl) ($dir | path join links proton0)

    dispatch $dir $script ["" dns-change] | ignore
    let calls = dispatcher-calls $dir | where { str starts-with "resolvectl " }
    assert equal $calls [$"resolvectl dnsovertls ($IFACE) no"] "home without a vpn: a push of NM's resets dot"
    rm $lab
}

# eduvpn replaces tor and portmaster on a foreign link and hands both back; its resolver is asked without dot.
def eduvpn-cases [dir: path, script: path]: nothing -> nothing {
    let link = $dir | path join links eduVPN
    let no_dot = "resolvectl dnsovertls eduVPN no"
    window-open $dir $script
    dispatch $dir $script [$IFACE portal-end] | ignore
    ended $dir "before eduvpn"

    dispatch $dir $script [eduVPN pre-up] | ignore
    assert not (unit-up $dir $PORTMASTER_UNIT) "eduvpn pre-up: portmaster clobbers the handshake's mark"

    touch $link
    dispatch $dir $script [eduVPN up] | ignore
    assert ($no_dot in (dispatcher-calls $dir)) "eduvpn up: its resolver is asked over dot"
    for event in [[$IFACE up] ["" portmaster] ["" dns-change]] {
        dispatch $dir $script $event | ignore
        for unit in [$TOR_UNIT $PORTMASTER_UNIT] { assert not (unit-up $dir $unit) $"($event | str join ' ') under eduvpn: ($unit) runs" }
    }
    assert ($no_dot in (dispatcher-calls $dir)) "a push of NM's under eduvpn puts dot back"
    assert (unit-up $dir fw-egress.service) "eduvpn lifted the kill switch"

    # the link lingers until NM deletes it
    dispatch $dir $script [eduVPN down] | ignore
    for unit in [$TOR_UNIT $PORTMASTER_UNIT] { assert (unit-up $dir $unit) $"eduvpn down: ($unit) is not back" }
    rm $link
}

# The firewall button drops the lockdown's marker: a foreign link unplugged later still gives everything else back.
def firewall-pressed [dir: path, script: path]: nothing -> nothing {
    window-open $dir $script
    dispatch $dir $script [$IFACE portal-end] | ignore
    ended $dir "before the firewall press"
    dispatch $dir $script [$IFACE up] | ignore

    # toggle-root firewall default, then the foreign usb link is pulled and the trusted one stays
    rm (run-file $dir persona-lockdown)
    $"($IFACE)\n" | save --force (run-file $dir trusted-network)
    dispatch $dir $script [eth8 down] | ignore
    let calls = dispatcher-calls $dir
    assert not (unit-up $dir $TOR_UNIT) "unplugged after a firewall press: tor stays on"
    for want in [$"sysctl -wq net.ipv6.conf.($IFACE).disable_ipv6=0" "systemctl unmask --runtime avahi-daemon.service"] {
        assert ($want in $calls) $"unplugged after a firewall press: no ($want): ($calls | to nuon)"
    }
    assert ("systemctl start fw-inbound.service" not-in $calls) "the firewall I picked was changed"

    dispatch $dir $script [eth8 down] | ignore
    assert (dispatcher-calls $dir | is-empty) "a container's link going down on a trusted machine re-decides everything"
}

def main [] {
    let dir = mktemp --directory --tmpdir dot-persona-test-XXXXXX
    let script = stage $dir

    let cases = [
        [what policy trusted started stopped];
        ["no policy file, foreign" null false $LOCKDOWN [avahi-daemon.socket]]
        ["an unknown policy, foreign" bogus false $LOCKDOWN [avahi-daemon.socket]]
        ["lockdown-tor, foreign" lockdown-tor false $LOCKDOWN [avahi-daemon.socket]]
        ["lockdown-tor, trusted" lockdown-tor true [avahi-daemon.socket fw-egress.service fw-inbound.service] []]
        ["no policy file, trusted" null true [avahi-daemon.socket fw-egress.service fw-inbound.service] []]
        ["firewall-only, foreign" firewall-only false [fw-lockdown.service] [avahi-daemon.socket fw-egress.service]]
        ["firewall-only, trusted" firewall-only true [avahi-daemon.socket fw-inbound.service] [fw-egress.service]]
        ["off, foreign" off false [avahi-daemon.socket fw-inbound.service] [fw-egress.service]]
    ]

    for c in $cases {
        let calls = event $dir $script $c.policy $c.trusted
        let started = units $calls start

        # the nas mount follows home, which no case is: every up away stops it
        assert ("mnt-homelab.mount" in (units $calls stop)) $"($c.what): an up away left the nas mounted"
        assert ("mnt-labtokens.mount" in (units $calls stop)) $"($c.what): an up away left the token share mounted"

        let stopped = units $calls stop | where $it not-in [mnt-homelab.mount mnt-labtokens.mount]

        assert equal $started ($c.started | sort) $"($c.what): started ($started | to nuon), wants ($c.started | to nuon)"
        assert equal $stopped ($c.stopped | sort) $"($c.what): stopped ($stopped | to nuon), wants ($c.stopped | to nuon)"

        let v6 = $calls | where ($it | str contains $"net.ipv6.conf.($IFACE).disable_ipv6=") | get --optional 0
        let v6_off = ($v6 | default "" | str ends-with "=1")
        let wants_off = not $c.trusted and $c.policy not-in [firewall-only off]

        assert equal $v6_off $wants_off $"($c.what): ipv6 on the link ($v6)"
    }

    # the foreign link's down (its node gone) lifts the lockdown, and with it ipv6 off on the trusted link left
    let calls = event $dir $script lockdown-tor true [eth8 down]
    assert ($"sysctl -wq net.ipv6.conf.($IFACE).disable_ipv6=0" in $calls) (
        $"lockdown lifted by a down: ipv6 stays off on ($IFACE): ($calls | to nuon)"
    )

    # a down at home (sleep, a carrier blip) has no route to unmount over; the next up decides
    assert ("mnt-homelab.mount" not-in (units $calls stop)) $"a down stopped the nas mount: ($calls | to nuon)"
    assert ("mnt-labtokens.mount" not-in (units $calls stop)) $"a down stopped the token share: ($calls | to nuon)"

    # off trusts every network: a portal's end gives the link back its resolver as on any up
    let calls = event $dir $script off false [$IFACE portal-end]
    let foreign = $"resolvectl default-route ($IFACE) no" in $calls
    assert (not $foreign and $"resolvectl dnsovertls ($IFACE) opportunistic" in $calls) (
        $"off, portal end: foreign dns on ($IFACE): ($calls | to nuon)"
    )

    # dot on every trusted network but the home link, whose only resolver is the lab's, which serves none
    let root = $dir | path join root
    "HOMELAB_DNS=192.0.2.53\n" | save --force ($root | path join etc NetworkManager homelab.env)

    let calls = event $dir $script lockdown-tor true
    assert ($"resolvectl dnsovertls ($IFACE) opportunistic" in $calls) $"trusted, not home: ($calls | to nuon)"

    $"($IFACE)\n" | save --force ($root | path join run home-network)
    let calls = event $dir $script lockdown-tor true
    assert ($"resolvectl dnsovertls ($IFACE) no" in $calls) $"home with a lab resolver: dot probed ($calls | to nuon)"

    let calls = event $dir $script off false [$IFACE portal-end]
    assert ($"resolvectl dnsovertls ($IFACE) no" in $calls) $"home, portal end: dot probed ($calls | to nuon)"

    # wg0 asks the lab for the lab's names alone, in the clear; without a domain it keeps wg-quick's settings
    let calls = event $dir $script lockdown-tor false [wg0 up]
    assert not ($calls | any { $in starts-with "resolvectl domain wg0" }) $"wg0 without a lab domain: ($calls | to nuon)"
    "HOMELAB_DNS=192.0.2.53\nHOMELAB_DOMAIN=lab.example\n" | save --force ($root | path join etc NetworkManager homelab.env)
    let calls = event $dir $script lockdown-tor false [wg0 up]
    # the house's address of the resolver is out of the tunnel's reach
    assert not ($calls | any { $in starts-with "resolvectl dns wg0 " }) $"wg0 up: its resolver replaced: ($calls | to nuon)"
    for want in ["domain wg0 ~lab.example" "default-route wg0 no" "dnsovertls wg0 no" "dnssec wg0 no"] {
        assert ($"resolvectl ($want)" in $calls) $"wg0 up: no resolvectl ($want): ($calls | to nuon)"
    }

    rm ($root | path join etc NetworkManager homelab.env)
    let calls = event $dir $script lockdown-tor true
    assert ($"resolvectl dnsovertls ($IFACE) opportunistic" in $calls) $"home without a lab: ($calls | to nuon)"

    portal-cases $dir $script
    portal-tor-cases $dir $script
    home-dns-cases $dir $script
    eduvpn-cases $dir $script
    firewall-pressed $dir $script
    rm --recursive --force $dir
}
