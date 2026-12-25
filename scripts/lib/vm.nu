# The VM test: a libvirt guest from the lsck0 iso with an answer file, watched through beacons, per vm/scenarios.nuon.

use std/assert
use fetch.nu [fetch-file-large fetch-unpinned]
use state.nu [xdg file-trim]
use platform.nu [PLATFORM_NAME_FILE platform-options-read]
use proc.nu [wait-until]
use iso.nu [iso-signer-verify ISO_LATEST]
use log.nu [log-warn]
use invariants.nu [invariants-load]
use ../../platforms/homelab.nu

const REPO = path self ../..
const VM_DIR = path self vm
const SCENARIOS = path self vm/scenarios.nuon
const CONNECT = "qemu:///session"
const CACHE_NAME = "vm-test"
const POOL_STALE_NAME = '^(vm-test|vmtest)-'
# a vm's name lands in paths that get removed, in shell lines and in pkill patterns
const VM_NAME = '^[A-Za-z0-9][A-Za-z0-9._-]*$'
const PROCESSES = [socat pasta passt]
const GIT_OBJECT = '^[0-9a-f]{40}$'
const SHA256 = '^[0-9a-f]{64}$'
const CIDR = '^[0-9A-Fa-f.:]+/\d{1,3}$'
# next to the lsck0 repo's $arch dirs on the lab's public mirror
const ISO_URL = $homelab.HOMELAB.mirror.lsck0 | str replace '$arch' $"iso/($ISO_LATEST)"
const ANSWERS_LABEL = "LSCK0"
const ANSWERS_NAME = "lsck0.nuon"
export const USER = "luca"
const PROFILE = "luca"
const PASSWORD = "admin"
const PLATFORM = "vm"
const DISK = "/dev/vda"
# the guest's watcher port; the host side takes the first free one from there
const PORT = 8765
const PORT_SPAN = 32
const LOOPBACK = "127.0.0.1"
# passt's view for the guest: it maps the gateway to its namespace's loopback, which pasta -T forwards to the host's
const GUEST_ADDRESS = "10.0.2.15/24"
const GUEST_GATEWAY = "10.0.2.2"
const GUEST_MAC = "52:54:00:4c:53:30"
# the host's resolver, through passt and pasta; a scenario's dns replaces it
const GUEST_DNS = "10.0.2.3"
# the namespace's own link, off every cidr a scenario blocks
const NAMESPACE_ADDRESS = "10.123.0.2"
const NAMESPACE_GATEWAY = "10.123.0.1"
const NAMESPACE_PREFIX = 24
const NETDEV = "vmtest"
# a pcie.0 slot libvirt's own devices leave free, or qemu hands slot 1 to the nic before the video card
const NETDEV_SLOT = "0x10"
# libvirt session's qemu is not our child: its threads get the run's low priority by hand, everything else through this
const NICENESS = 19
const LOW_PRIORITY = $"nice -n ($NICENESS) ionice -c3"
# sun_path's 108 bytes, its closing nul among them
const SOCKET_PATH_BYTES_MAX = 107
const SOCKET_WAIT = 10sec
const SOCKET_POLL = 200ms
# desktop/portmaster's launcher, unprompted via polkit: pasta and passt as group vmnet, whose DoT portmaster passes
const VM_NET = "/usr/local/bin/vm-net"
const FIRMWARE_DIR = "/usr/share/edk2/x64"
# secure boot firmware with an empty variable store: Setup Mode, so the install enrolls its own keys
const FIRMWARE_CODE = "OVMF_CODE.secboot.4m.fd"
const FIRMWARE_VARS = "OVMF_VARS.4m.fd"
# the iso's systemd-boot appends this SMBIOS string to its entries' command line: the stub then takes the answers' unsigned source
const ISO_CMDLINE_EXTRA = "-smbios type=11,value=io.systemd.boot.kernel-cmdline-extra=lsck0.insecure=1"
const POLL = 15sec
const DISK_GIB = 200
const MEMORY_MIB = 12288
const VCPUS = 8
const BOOTSTRAP_TIMEOUT = 1hr
const CHAIN_TIMEOUT = 12hr
const SNAPSHOT_REF = "refs/vm-test/snapshot"
const SCENARIO_ALL = "all"
const SCENARIO_SEPARATOR = ","
const HOST_LAN = "host-lan"
# base/networkmanager's homelab_subnets on the run's platform and the host's own
const HOMELAB = "homelab"
# mirror.lsck0.dev's public addresses, so a run can take the whole lab down
const LSCK0 = "lsck0"
const NETWORK_MODULE = "base/networkmanager"
# the guest's resolver at home when no platform names a homelab_dns
const DNS_FALLBACK = "9.9.9.9"
const BEACON_BOOTSTRAP_OK = "bootstrap-ok"
const DOMAIN_DOWN = ["shut off" "crashed"]
const STAGES = [install config]
const STAGE_STOPPED = "stopped"
const STAGE_OUTCOMES = [ok failed $STAGE_STOPPED]
# the guest end is /dev/virtio-ports/<name>: stage-report.nu writes its archive and verdict there, past any firewall
const CHANNEL_NAME = "lsck0.report"
const CHANNEL_BEACON = "beacon"
const CHANNEL_LOGS = "logs.tgz"
const STATUS_FILE = "status.json"

# virsh on the session connection, its stdout; a failure raises its stderr's last line.
def --wrapped virsh [...args: string]: nothing -> string {
    assert ($args | is-not-empty) "virsh: with no command it opens its shell and waits on stdin"
    assert (not ($args.0 | str starts-with "-")) $"virsh: ($args.0) is no command, its options are set here"
    let run = ^virsh -q -c $CONNECT ...$args | complete
    let cause = $run.stderr | str trim | lines | last 1 | get 0? | default $"exited ($run.exit_code)"
    if $run.exit_code != 0 { error make {msg: $"virsh ($args | str join ' '): ($cause)"} }
    $run.stdout
}

def --wrapped low [...args: string]: any -> any {
    assert ($args | is-not-empty) $"low: no command after ($LOW_PRIORITY)"
    $in | run-external ...($LOW_PRIORITY | split row " ") ...$args
}

# The vm's cache dir, not created: a plan and a teardown write nothing.
def cache-path [name: string]: nothing -> path {
    if $name !~ $VM_NAME { error make {msg: $"vm name ($name | to nuon): letters, digits, dots, dashes and underscores only"} }
    xdg cache $CACHE_NAME | path join $name
}

def cache-dir [name: string]: nothing -> path {
    let dir = cache-path $name
    mkdir $dir
    $dir
}

export def vm-scenario-names []: nothing -> list<string> {
    let all = open $SCENARIOS
    let names = ($all.scenarios | columns) ++ ($all.presets | columns) ++ [$SCENARIO_ALL]
    assert equal ($names | uniq) $names $"($SCENARIOS): a name for two things: ($names | uniq --repeated | str join ' ')"
    assert ($names | all { $in !~ $"[($SCENARIO_SEPARATOR)\\s]" }) $"($SCENARIOS): --scenario splits a name in two: ($names | to nuon)"
    $names
}

# Merges the next record's keys in, refusing a key two scenarios set to different values.
def merge-strict [what: string, merged: record, next: record]: nothing -> record {
    assert ($what != "") "merge-strict: a disagreement needs the field it is in"
    let both = $next | transpose key value | reduce --fold $merged {|e, acc|
        let have = $acc | get --optional $e.key

        if $have != null and $have != $e.value {
            error make {msg: $"scenarios disagree on ($what) ($e.key): ($have | to nuon) and ($e.value | to nuon)"}
        }

        $acc | upsert $e.key $e.value
    }

    assert ($next | columns | all { $in in $both }) $"merge-strict ($what): dropped a key of ($next | to nuon)"
    $both
}

def one-of [what: string, values: list<any>]: nothing -> any {
    assert ($what != "") "one-of: a disagreement needs the field it is in"
    let distinct = $values | uniq
    if ($distinct | length) > 1 { error make {msg: $"scenarios disagree on ($what): ($distinct | to nuon)"} }
    $distinct | get --optional 0
}

# One run's whole setup: the selected scenarios over the base one, and the platform and profile they need.
def scenario-resolve [spec: record, platform: any, profile: any]: nothing -> record {
    assert ($spec.names | is-not-empty) $"scenario-resolve ($spec.label): no scenario to run"
    let all = open $SCENARIOS
    let platform = $platform | default $spec.platform | default $PLATFORM
    assert ($all.base in $all.scenarios) $"($SCENARIOS): the base ($all.base) is no scenario"
    let base = $all.scenarios | get $all.base

    let chosen = $spec.names | uniq | each {|n|
        let s = $all.scenarios | get --optional $n
        if $s == null { error make {msg: $"no scenario ($n), one of (vm-scenario-names | str join ' ')"} }
        $s
    }

    let field = {|key| $chosen | each { get --optional $key } | compact }
    let networks = do $field network
    let block = $networks | each { $in.block? | default [] } | flatten | uniq
    let bad = $block | where {|b| $b not-in [$HOST_LAN $HOMELAB $LSCK0] and not ($b =~ '^(\d{1,3}\.){3}\d{1,3}/\d{1,2}$') }

    if ($bad | is-not-empty) { error make {msg: $"($SCENARIOS): block ($bad | str join ' ') is no cidr, ($HOST_LAN), ($HOMELAB) nor ($LSCK0)"} }
    let required = one-of profile (do $field profile)

    if $required != null and $profile != null and $profile != $required {
        error make {msg: $"scenario ($spec.label) needs profile ($required), not ($profile)"}
    }

    let combine = {|key| do $field $key | reduce --fold {} {|r, acc| merge-strict $key $acc $r } }
    let stages = do $combine stages
    let outcome_bad = $stages | items {|s, o| if $s not-in $STAGES or $o not-in $STAGE_OUTCOMES { $"($s): ($o)" } } | compact

    if ($outcome_bad | is-not-empty) {
        error make {msg: $"($SCENARIOS): stages ($outcome_bad | str join ', '), wants ($STAGES | str join '|'): ($STAGE_OUTCOMES | str join '|')"}
    }

    {
        label: $spec.label
        scenarios: ($spec.names | uniq)
        platform: $platform
        profile: ($profile | default $required | default $PROFILE)
        answers: (($base.answers? | default {}) | merge (do $combine answers))
        expect: (($base.expect? | default {}) | merge (do $combine expect) | home-expect $platform)
        network: {
            block: $block
            dns: (one-of dns ($networks | each { $in.dns? } | compact))
            ipv6: (one-of ipv6 ($networks | each { $in.ipv6? } | compact) | default true)
        }
        stages: $stages
        failures_allowed: (do $field failures_allowed | flatten | uniq)
        stopped: ($all.stopped? | default {})
        usb_redirect: (do $field usb_redirect | all { $in })
        extra_packages: (do $field extra_packages | flatten | uniq)
        replace: (do $field replace | flatten)
    }
}

# base/networkmanager keeps the wired nic's hardware mac (so home_network can be yes) only where home_wired holds.
def home-expect [platform: string]: record -> record {
    let expect = $in
    if ($expect.home_network? | default "") != "yes" { return $expect }
    assert (($expect | describe) starts-with record) $"home-expect ($platform): expect is no record: ($expect | to nuon)"
    let facts = open ($REPO | path join platforms $"($platform).nuon")
    let set = platform-options-read $REPO $platform | get --optional $NETWORK_MODULE | get --optional home_wired
    let wired_home = $set | default (($facts.form_factor? | default vm) in [desktop vm])

    if $wired_home { $expect } else { $expect | upsert home_network "no" }
}

# The runs a --scenario value asks for: a comma list of scenarios and presets is one run, all is each of them alone.
export def vm-scenario-plan [spec: string, platform: any, profile: any]: nothing -> list<record> {
    let all = open $SCENARIOS
    let preset = {|name, p| {label: $name, names: $p.scenarios, platform: ($p.platform? | default null)} }

    let specs = if $spec == $SCENARIO_ALL {
        let alone = $all.scenarios | columns | each {|n| {label: $n, names: [$n], platform: null} }
        $alone ++ ($all.presets | transpose name p | each {|e| do $preset $e.name $e.p })
    } else {
        let tokens = $spec | split row $SCENARIO_SEPARATOR | str trim | where $it != ""

        if ($tokens | is-empty) or $SCENARIO_ALL in $tokens and ($tokens | length) > 1 {
            error make {msg: $"--scenario takes a comma list of (vm-scenario-names | str join ' '), or ($SCENARIO_ALL) alone"}
        }

        let parts = $tokens | each {|t|
            let p = $all.presets | get --optional $t
            if $p != null { do $preset $t $p } else { {label: $t, names: [$t], platform: null} }
        }

        let platforms = $parts | each { $in.platform } | compact

        [{
            label: ($tokens | str join "+")
            names: ($parts | each { $in.names } | flatten)
            platform: (one-of "preset platform" $platforms)
        }]
    }

    assert ($specs | is-not-empty) $"vm-scenario-plan ($spec): no run at all, that would pass"
    assert equal ($specs.label | uniq) $specs.label $"vm-scenario-plan ($spec): two runs of one label share their logs dir"
    $specs | each {|s| scenario-resolve $s $platform $profile }
}

# The snapshot files a run changes, read through `read` (the working tree for a plan, the snapshot index for a run).
export def vm-snapshot-edits [run: record, read: closure]: nothing -> list<record> {
    assert ($run.replace | all { not ($in.path | str starts-with "/") }) $"($run.label): replaces outside the checkout: ($run.replace | to nuon)"
    let platform_file = $"platforms/($run.platform).nuon"

    let extras = if ($run.extra_packages | is-empty) { [] } else {
        let text = do $read $platform_file
        if $text == null { error make {msg: $"extra packages need a platform file, ($platform_file) is none"} }
        let p = $text | from nuon
        [{path: $platform_file, text: ($p | upsert extra_packages (($p.extra_packages? | default []) ++ $run.extra_packages) | to nuon --indent 4)}]
    }

    let replaced = $run.replace | each {|r|
        let text = do $read $r.path

        if $text == null or not ($text =~ $r.pattern) {
            error make {msg: $"($SCENARIOS): ($r.path) has no match for '($r.pattern)', the scenario no longer applies"}
        }

        let edited = $text | str replace --regex $r.pattern $r.to
        if $edited == $text { error make {msg: $"($SCENARIOS): ($r.path): the replacement leaves the file as it is"} }
        {path: $r.path, text: $edited}
    }

    let edits = $extras ++ $replaced
    assert equal ($edits.path? | default [] | uniq | length) ($edits | length) $"($run.label): two edits of one file, the last would undo the first"
    $edits
}

# The mirror host's IPv4 /32s, asked of the guest's resolver: the host's split dns answers with the lab address.
def lsck0-addresses [dns: string]: nothing -> list<string> {
    assert ($dns =~ '^[0-9A-Fa-f.:]+$') $"lsck0-addresses: dig needs a resolver's address, not ($dns | to nuon)"
    let host = $homelab.HOMELAB.mirror.lsck0 | url parse | get host

    let found = ^dig +short +time=3 +tries=2 A $host $"@($dns)" | complete | get stdout | lines
        | where $it =~ '^(\d{1,3}\.){3}\d{1,3}$' | uniq

    if ($found | is-empty) { error make {msg: $"($LSCK0): ($host) does not resolve at ($dns)"} }
    $found | each { $"($in)/32" }
}

def host-lan-subnets []: nothing -> list<string> {
    let dev = ^ip -j -4 route show default | from json | get --optional 0.dev
    if $dev == null { error make {msg: $"($HOST_LAN): the host has no default route"} }
    let subnets = ^ip -j -4 route show dev $dev scope link proto kernel | from json | get --optional dst
    if ($subnets | is-empty) { error make {msg: $"($HOST_LAN): ($dev) has no subnet of its own to block"} }
    $subnets
}

# The homelab's subnets and resolver from these platforms' networkmanager options; a lab platform's default to the lab.
export def vm-homelab [platforms: list<string>]: nothing -> record {
    assert ($platforms | is-not-empty) "vm-homelab: no platform, so a scenario would block no lab subnet"
    let lab = {homelab_subnets: $homelab.HOMELAB.subnets, homelab_dns: $homelab.HOMELAB.router}
    assert ($lab.homelab_subnets | is-not-empty) "vm-homelab: lab.json names no subnet, a run blocking the lab would reach it"

    let options = $platforms | uniq | each {|p|
        let set = platform-options-read $REPO $p | get --optional $NETWORK_MODULE
        let lab_platform = try { open ($REPO | path join platforms $"($p).nuon") | get --optional facts.homelab | default false } catch { false }
        if $lab_platform { $lab | merge ($set | default {}) } else { $set }
    } | compact

    {
        subnets: ($options | each { $in.homelab_subnets? | default [] } | flatten | uniq)
        dns: ($options | each { $in.homelab_dns? } | compact | get --optional 0)
    }
}

# One run's blocked cidrs, guest resolver (forward: passt relays 10.0.2.3 to it) and IPv6, from the host's facts.
export def vm-network [run: record, host: record]: nothing -> record {
    assert ($LSCK0 not-in $run.network.block or ($host.lsck0? | is-not-empty)) $"vm-network ($run.label): ($LSCK0) is to be blocked, no address given"
    let block = $run.network.block | each {|b|
        if $b == $HOST_LAN { $host.lan } else if $b == $HOMELAB { $host.lab } else if $b == $LSCK0 { $host.lsck0? | default [] } else { [$b] }
    } | flatten | uniq

    assert ($block | all { $in =~ $CIDR }) $"vm-network ($run.label): no cidr, its route would fail: ($block | to nuon)"

    {
        block: $block
        dns: ($run.network.dns | default $host.home_dns | default $DNS_FALLBACK)
        forward: ($run.network.dns == null)
        ipv6: $run.network.ipv6
    }
}

# The guest's network: passt in a pasta namespace of my own, where the blocked cidrs are unreachable routes.
def run-network [name: string, run: record, host_port: int = $PORT]: nothing -> record {
    let dir = cache-path $name
    let socket = $dir | path join passt.sock

    if ($socket | str length --utf-8-bytes) > $SOCKET_PATH_BYTES_MAX {
        error make {msg: $"vm name ($name) is too long: ($socket) passes the ($SOCKET_PATH_BYTES_MAX) bytes a unix socket's path may have"}
    }

    let lab = vm-homelab ([(file-trim $PLATFORM_NAME_FILE) $run.platform] | where $it != "")
    let lsck0 = if $LSCK0 in $run.network.block { lsck0-addresses ($run.network.dns | default $lab.dns | default $DNS_FALLBACK) } else { [] }
    let host = {lan: (if $HOST_LAN in $run.network.block { host-lan-subnets } else { [] }), lab: $lab.subnets, home_dns: $lab.dns, lsck0: $lsck0}

    vm-network $run $host | merge {
        host_port: $host_port
        socket: $socket
        pidfile: (vm-processes $name | where what == pasta | get 0.pidfile)
        log: ($dir | path join network.log)
    }
}

# passt runs as pid 1 of pasta's namespace, so only pasta writes a pidfile; passt goes by its socket.
export def vm-network-command [net: record]: nothing -> list<string> {
    assert ($net.block | all { $in =~ $CIDR }) $"vm-network-command: a block lands in sh -c: ($net.block | to nuon)"
    assert ($net.dns !~ '[^0-9A-Fa-f.:]') $"vm-network-command: the resolver lands in sh -c: ($net.dns | to nuon)"
    assert ($net.socket !~ '[\s;&|$`"''<>()]') $"vm-network-command: the socket lands in sh -c: ($net.socket | to nuon)"
    assert ($net.host_port > 0) $"vm-network-command: no host port: ($net.host_port)"
    let dns = if $net.forward { [-D $GUEST_DNS --dns-forward $GUEST_DNS --dns-host $net.dns] } else { [-D $net.dns] }
    let family = if $net.ipv6 { [] } else { [-4] }
    let passt = [passt -f -s $net.socket ...$family -a $GUEST_ADDRESS -g $GUEST_GATEWAY ...$dns] | str join " "
    let inner = $net.block | each { $"ip route add unreachable ($in)" } | append $"exec ($passt)" | str join " && "

    [
        ...($LOW_PRIORITY | split row " ")
        pasta --config-net -a $NAMESPACE_ADDRESS -n ($NAMESPACE_PREFIX | into string) -g $NAMESPACE_GATEWAY
        -T $"($PORT):($net.host_port)" -P $net.pidfile -- sh -c $inner
    ]
}

# Without vm-net (missing, or pkexec refused over ssh) the plain launch runs, and portmaster may block the guest's DoT.
def network-start [name: string, net: record]: nothing -> nothing {
    network-stop $name

    let elevated = if ($VM_NET | path exists) and (which pkexec | is-not-empty) {
        let flags = [$net.socket $net.pidfile $net.log ($net.host_port | into string) $net.dns
            ($net.forward | into string) ($net.ipv6 | into string) ...$net.block]
        ^pkexec --disable-internal-agent --keep-cwd $VM_NET ...$flags | complete
    } else {
        {exit_code: 1, stderr: $"($VM_NET) or pkexec missing"}
    }

    if $elevated.exit_code != 0 {
        let reason = $elevated.stderr | str trim
        log-warn $"dot test: vm-net failed \(($reason)\), plain network launch: portmaster may block the guest's DoT"
        let words = vm-network-command $net
        assert ($words | all { $in !~ "'" }) $"network-start: a quote in a word ends its quoting: ($words | to nuon)"
        let argv = $words | each { $"'($in)'" } | str join " "

        let launch = cache-dir $name | path join network-launch.sh

        $"($argv) > '($net.log)' 2>&1 &\n" | save --force $launch
        ^bash $launch
    }

    if not (wait-until $SOCKET_WAIT $SOCKET_POLL { $net.socket | path exists }) {
        error make {msg: $"passt did not come up, see ($net.log)"}
    }
}

# What a run leaves running outside libvirt; teardown, destroy and the next run stop them, as ctrl+c ends only nu.
export def vm-processes [name: string]: nothing -> table {
    let dir = cache-path $name

    let processes = [
        [what pidfile pattern];
        [socat ($dir | path join socat.pid) $"serve.sh ($dir | path join host)"]
        [pasta ($dir | path join pasta.pid) $"pasta .*-P ($dir | path join pasta.pid)"]
        [passt null $"passt .*-s ($dir | path join passt.sock)"]
    ]

    assert equal $processes.what $PROCESSES "vm-processes: a process no teardown stops"
    # pkill takes the pattern from every process of this user
    assert ($processes.pattern | all { str contains $dir }) $"vm-processes: a pattern that matches another vm's: ($processes | to nuon)"
    $processes
}

def processes-stop [name: string, what: list<string>]: nothing -> nothing {
    assert ($what | all { $in in $PROCESSES }) $"processes-stop: nothing here starts ($what | str join ' '), one of ($PROCESSES | str join ' ')"
    for p in (vm-processes $name | where what in $what) {
        if $p.pidfile != null and ($p.pidfile | path exists) {
            let pid = open --raw $p.pidfile | str trim
            # a stale pidfile's pid may belong to anything by now
            let comm = file-trim $"/proc/($pid)/comm"

            if $comm == $p.what { ^kill $pid | complete | ignore }
            rm --force $p.pidfile
        }

        ^pkill -u ($env.USER) -f $p.pattern | complete | ignore
    }
}

def network-stop [name: string]: nothing -> nothing {
    processes-stop $name [pasta passt]
    rm --force (cache-path $name | path join passt.sock)
}

export def screenshot [name: string]: nothing -> path {
    let png = cache-dir $name | path join screen.png
    let ppm = cache-dir $name | path join screen.ppm
    virsh screenshot $name $ppm | ignore
    ^magick $ppm $png

    $png
}

# Starts this vm's host server on the first free port from $PORT, after stopping a stale one of its own.
def host-start [name: string]: nothing -> record {
    assert ($VM_DIR | path join serve.sh | path exists) $"host-start: ($VM_DIR)/serve.sh is gone, every beacon would be lost"
    processes-stop $name [socat]
    let dir = cache-dir $name | path join host
    assert ($dir !~ "['\\s]") $"host-start: socat's EXEC splits its command at a space or quote: ($dir)"
    let taken = ^ss -Hltn | lines | parse --regex ':(?<port>\d+)\s' | get port | into int
    let port = $PORT..($PORT + $PORT_SPAN) | where $it not-in $taken | get --optional 0

    if $port == null { error make {msg: $"no free port from ($PORT) to ($PORT + $PORT_SPAN)"} }
    rm --recursive --force $dir
    mkdir ($dir | path join upload)
    "" | save ($dir | path join beacons)
    let pidfile = vm-processes $name | where what == socat | get 0.pidfile
    let serve = $"socat TCP-LISTEN:($port),bind=($LOOPBACK),reuseaddr,fork EXEC:'bash ($VM_DIR)/serve.sh ($dir)'"

    ^bash -c $"($LOW_PRIORITY) ($serve) > /dev/null 2>&1 & echo $! > '($pidfile)'"
    {dir: $dir, port: $port}
}

def beacons [host: record]: nothing -> list<string> {
    assert ($host.dir | str starts-with "/") $"beacons: ($host.dir) is not the dir host-start made"
    open --raw ($host.dir | path join beacons) | lines
}

def channel-file [name: string]: nothing -> path {
    cache-path $name | path join report.log
}

# The lines stage-report.nu wrote to the virtio channel under one tag, the tag cut off.
def channel-lines [name: string, tag: string]: nothing -> list<string> {
    assert ($tag =~ '^[a-z.]+$') $"channel-lines: stage-report.nu cuts its lines at the first space, not ($tag | to nuon)"
    let file = channel-file $name
    if not ($file | path exists) { return [] }
    open --raw $file | decode utf-8 | lines | where ($it | str starts-with $"($tag) ") | each { str substring (($tag | str length) + 1).. }
}

# The published iso, cached and checked against its .sha256 and the lab's iso signer; --iso takes a local build.
def iso-latest []: nothing -> path {
    assert ($ISO_URL | str starts-with "https://") $"iso-latest: ($ISO_URL) is no https address"
    assert ($ISO_URL | str ends-with ".iso") $"iso-latest: ($ISO_URL) names no iso"
    let iso = xdg cache $CACHE_NAME | path join ($ISO_URL | path basename)
    for part in [sha256 sig] {
        let got = fetch-unpinned $"($ISO_URL).($part)" $"($iso).($part)"
        if $got.exit_code != 0 { error make {msg: $"download of ($ISO_URL).($part) failed: ($got.stderr | str trim)"} }
    }

    let want = open --raw $"($iso).sha256" | split row " " | first
    if $want !~ $SHA256 { error make {msg: $"($ISO_URL).sha256 holds no sha256: ($want)"} }
    if not (($iso | path exists) and (low sha256sum $iso | split row " " | first) == $want) { fetch-file-large $ISO_URL $want $iso }

    iso-signer-verify $iso $"($iso).sig"

    $iso
}

def answers-iso [name: string, bundle: any, run: record, user: string, report: string]: nothing -> path {
    assert ($user != "") "answers-iso: the install would ask for the user name"
    assert ($report starts-with "http://") $"answers-iso: the guest reports over http, not to ($report)"
    let dir = cache-dir $name | path join answers
    rm --recursive --force $dir
    mkdir $dir
    let given = {|n| $env | get --optional $n | default "" }

    let passthrough = [
        [var key value];
        [BOOTSTRAP_SERVER server ((do $given BOOTSTRAP_SERVER) == "1")]
        [BOOTSTRAP_SECURE_BOOT secure_boot (do $given BOOTSTRAP_SECURE_BOOT)]
        [BOOTSTRAP_HOSTNAME hostname (do $given BOOTSTRAP_HOSTNAME)]
        [BOOTSTRAP_GROUPS groups (do $given BOOTSTRAP_GROUPS | split row --regex '\s+' | where $it != "")]
        [BOOTSTRAP_SSH_KEY ssh_key (do $given BOOTSTRAP_SSH_KEY)]
    ] | where {|r| (do $given $r.var) != "" } | each {|r| [$r.key $r.value] } | into record

    if $bundle != null { assert ($bundle | path exists) $"answers-iso: no snapshot at ($bundle), the guest would install master" }
    let source = if $bundle == null { {} } else {
        cp $bundle ($dir | path join snapshot.bundle)
        let lfs = snapshot-lfs $name
        if $lfs != null { cp $lfs ($dir | path join snapshot-lfs.tar) }
        {source: ({bundle: snapshot.bundle} | merge (if $lfs == null { {} } else { {lfs: snapshot-lfs.tar} }))}
    }

    {
        username: $user, profile: $run.profile, platform: $run.platform, disk: $DISK, password: $PASSWORD
        unattended: true, report: $report
    } | merge $run.answers | merge $passthrough | merge $source | to nuon | save --force ($dir | path join $ANSWERS_NAME)

    let iso = cache-dir $name | path join answers.iso
    low xorriso -as mkisofs -quiet -V $ANSWERS_LABEL -J -r -o $iso $dir

    $iso
}

def pool-prefix [name: string]: nothing -> string {
    $"($CACHE_NAME)-($name)-"
}

# A pool's target dir from its pool-dumpxml; empty for a pool with none (rbd, gluster) or one gone since the listing.
export def vm-pool-target [xml: string]: nothing -> string {
    try {
        $xml | from xml | get content | where tag == target | get 0.content | where tag == path | get 0.content.0.content
    } catch { "" }
}

def pools []: nothing -> table<name: string, path: string> {
    virsh pool-list --all --name | lines | str trim | where $it != ""
        | each {|p| {name: $p, path: (vm-pool-target (virsh pool-dumpxml $p))} }
}

# The pools a vm's teardown removes: its own transient ones by name, and any on the dirs only vm-test writes, which
# older runs' virt-install left persistent and autostarted.
export def vm-pools-owned [pools: table<name: string, path: string>, name: string, dirs: list<path>]: nothing -> list<string> {
    assert ("" not-in $dirs) "vm-pools-owned: every pool without a target dir would count as the vm's"
    assert ($dirs | all { $in starts-with "/" }) $"vm-pools-owned: libvirt's paths are absolute: ($dirs | str join ' ')"
    assert ($name =~ $VM_NAME) $"vm-pools-owned: ($name | to nuon) is no vm's name, its prefix would take another's pools"
    $pools | where {|p| ($p.name | str starts-with (pool-prefix $name)) or $p.path in $dirs } | get name
}

# The vm-test pools, this naming and the older `vmtest-`, whose target dir is gone: autostarted, each fails every
# session libvirt start until undefined.
export def vm-pools-stale [pools: table<name: string, path: string>]: nothing -> list<string> {
    let relative = $pools | where {|p| $p.path != "" and not ($p.path | str starts-with "/") }
    assert ($relative | is-empty) $"vm-pools-stale: a relative dir reads as gone: ($relative | to nuon)"
    $pools | where {|p| $p.name =~ $POOL_STALE_NAME and $p.path != "" and not ($p.path | path exists) } | get name
}

# virt-install makes every dir a disk sits in that no pool covers a pool of its own, persistent and autostarted, with
# no flag against it; a transient pool per such dir, made first, keeps it from that. Returns the pools made.
def pools-create [name: string, dirs: list<path>]: nothing -> list<string> {
    assert ($dirs | all { $in starts-with "/" }) $"pools-create: libvirt takes absolute dirs alone: ($dirs | str join ' ')"
    assert ($name =~ $VM_NAME) $"pools-create: no teardown finds the pools of ($name | to nuon)"
    let covered = pools | get path

    $dirs | uniq | where $it not-in $covered | enumerate | each {|d|
        let pool = $"(pool-prefix $name)($d.index)"
        virsh pool-create-as $pool dir --target $d.item | ignore
        $pool
    }
}

# Stops each pool, which ends a transient one, and undefines a persistent one; the files in its dir stay.
def pools-remove [names: list<string>]: nothing -> nothing {
    assert ($names | all { $in != "" }) $"pools-remove: a pool without a name: ($names | to nuon)"
    for p in $names {
        # a pool another teardown stopped meanwhile is fine
        if $p in (virsh pool-list --name | lines | str trim) { try { virsh pool-destroy $p | ignore } }
        let left = virsh pool-list --all --name | lines | str trim
        if $p not-in $left { continue }
        try { virsh pool-undefine $p | ignore } catch {|e| log-warn $"dot test: pool ($p) stays: ($e.msg)" }
    }
}

export def vm-destroy [name: string]: nothing -> nothing {
    # first of all: it refuses a name that is no vm's
    let dir = cache-path $name
    assert (($dir | path basename) == $name) $"vm-destroy: would remove the disk in ($dir), not ($name)'s"
    # a domain already down, or never defined, has nothing to stop or undefine
    try { virsh destroy $name | ignore }
    try { virsh undefine $name --nvram | ignore }
    rm --force ($dir | path join disk.qcow2) ($dir | path join nvram.fd)
    # libvirt down: no pools to drop, and the network and host still stop
    let known = try { pools } catch { [] }
    pools-remove (vm-pools-owned $known $name [$dir (xdg cache $CACHE_NAME)] | append (vm-pools-stale $known) | uniq)
    network-stop $name
    processes-stop $name [socat]
}

# The working tree (untracked included) over HEAD as one commit, with the run's scenario edits on top.
def snapshot-bundle [name: string, run: record]: nothing -> path {
    let index = cache-dir $name | path join snapshot.index
    rm --force $index
    ^git -C $REPO fetch -q origin master

    let tree = with-env {GIT_INDEX_FILE: $index} {
        ^git -C $REPO read-tree HEAD
        low git -C $REPO add -A
        let read = {|p| let shown = ^git -C $REPO show $":($p)" | complete; if $shown.exit_code == 0 { $shown.stdout } }

        for e in (vm-snapshot-edits $run $read) {
            let mode = ^git -C $REPO ls-files --stage -- $e.path | split row " " | first
            assert ($mode in ["100644" "100755"]) $"snapshot-bundle: ($e.path) is no plain tracked file: mode '($mode)'"
            let blob = $e.text | ^git -C $REPO hash-object -w --stdin | str trim
            ^git -C $REPO update-index --cacheinfo $"($mode),($blob),($e.path)"
        }

        ^git -C $REPO write-tree | str trim
    }

    assert ($tree =~ $GIT_OBJECT) $"snapshot-bundle: git write-tree gave no tree: ($tree)"
    let commit = ^git -C $REPO commit-tree $tree -p HEAD -m "vm-test snapshot" | str trim
    assert ($commit =~ $GIT_OBJECT) $"snapshot-bundle: git commit-tree gave no commit: ($commit)"
    ^git -C $REPO update-ref $SNAPSHOT_REF $commit
    let bundle = cache-dir $name | path join snapshot.bundle
    low git -C $REPO bundle create $bundle $SNAPSHOT_REF ^origin/master

    $bundle
}

def snapshot-lfs [name: string]: nothing -> any {
    let oids = {|ref| ^git -C $REPO lfs ls-files --long $ref | lines | each {|l| $l | split row " " | first } }
    let git_dir = ^git -C $REPO rev-parse --absolute-git-dir | str trim

    assert ($git_dir | str starts-with "/") $"snapshot-lfs: ($git_dir) depends on the working directory"
    let added = do $oids $SNAPSHOT_REF | where $it not-in (do $oids origin/master) | uniq
    assert ($added | all { $in =~ $SHA256 }) $"snapshot-lfs: git lfs lists another first column: ($added | first 3 | to nuon)"

    let objects = $added
        | each {|oid| ["lfs" "objects" ($oid | str substring 0..1) ($oid | str substring 2..3) $oid] | path join }
        | where {|p| $git_dir | path join $p | path exists }

    let tar = cache-dir $name | path join snapshot-lfs.tar
    rm --force $tar
    if ($objects | is-empty) { return null }
    ^tar -cf $tar -C $git_dir ...$objects

    $tar
}

def virt-install-args [name: string, run: record, net: record]: nothing -> list<string> {
    assert ($name =~ $VM_NAME) $"virt-install-args: a comma or space splits virt-install's options: ($name)"
    let dir = cache-path $name

    assert ($dir !~ '[,\s]') $"virt-install-args: a comma or space splits virt-install's options: ($dir)"
    assert ($net.socket !~ '[,\s]') $"virt-install-args: a comma or space splits qemu's options: ($net.socket)"

    let firmware = [
        $"loader=($FIRMWARE_DIR)/($FIRMWARE_CODE),loader.readonly=yes,loader.type=pflash,loader.secure=yes"
        $"nvram.template=($FIRMWARE_DIR)/($FIRMWARE_VARS),nvram=($dir | path join nvram.fd)"
    ] | str join ","

    let netdev = $"-netdev stream,id=($NETDEV),server=off,addr.type=unix,addr.path=($net.socket)"

    [
        --connect $CONNECT --name $name --memory $MEMORY_MIB --vcpus $VCPUS --cpu host-passthrough
        --serial $"file,path=($dir | path join serial.log)"
        --channel $"file,path=(channel-file $name),target.type=virtio,target.name=($CHANNEL_NAME)"
        --osinfo archlinux --network none
        $"--qemu-commandline=($netdev) -device virtio-net-pci,netdev=($NETDEV),mac=($GUEST_MAC),bus=pcie.0,addr=($NETDEV_SLOT) ($ISO_CMDLINE_EXTRA)"
        --graphics "spice,listen=none" --video virtio --noautoconsole
        ...(if $run.usb_redirect { [] } else { [--redirdev none] })
        --features smm.state=on --tpm none --boot $firmware
        --disk $"path=($dir | path join disk.qcow2),size=($DISK_GIB),format=qcow2,bus=virtio,discard=unmap"
    ]
}

def vm-renice [name: string]: nothing -> nothing {
    let pid = open --raw (xdg runtime libvirt qemu run $"($name).pid") | str trim
    assert ($pid =~ '^[0-9]+$') $"vm-renice: libvirt's pidfile for ($name) holds ($pid | to nuon)"

    for task in (ls $"/proc/($pid)/task" | get name | path basename) {
        ^renice -n $NICENESS -p $task | complete | ignore
        ^ionice -c3 -p $task | complete | ignore
    }
}

# polled through hours of a run: a transient virsh failure (virtqemud restarting) reads as no state, and the poll goes on
def domain-state [name: string]: nothing -> string {
    try { virsh domstate $name | str trim } catch { "" }
}

# The iso's install beacons bootstrap-ok and powers off, or beacons bootstrap-fail; a power-off with neither crashed.
def bootstrap [name: string, iso: path, host: record, bundle: any, run: record, net: record, user: string]: nothing -> nothing {
    assert ($iso | path exists) $"bootstrap: no iso at ($iso)"
    let answers = answers-iso $name $bundle $run $user $"http://($GUEST_GATEWAY):($PORT)"
    rm --force (channel-file $name)
    # the domain names its disks by path, so the pools go once virt-install has made the disk and defined it
    let made = pools-create $name [(cache-path $name) ($iso | path expand --no-symlink | path dirname) ($answers | path dirname)]

    try {
        ^virt-install ...(virt-install-args $name $run $net) --cdrom $iso --disk $"path=($answers),device=cdrom,readonly=on"
    } catch {|e| pools-remove $made; error make $e }

    pools-remove $made
    vm-renice $name
    let deadline = (date now) + $BOOTSTRAP_TIMEOUT

    while (domain-state $name) not-in $DOMAIN_DOWN {
        if "bootstrap-fail" in (beacons $host) {
            error make {msg: $"the iso's install failed, see ($host.dir)/upload/bootstrap.log"}
        }

        if (date now) > $deadline { error make {msg: $"the iso's install still running after ($BOOTSTRAP_TIMEOUT), see `dot test shot`"} }
        sleep $POLL
    }

    if $BEACON_BOOTSTRAP_OK not-in ((beacons $host) ++ (channel-lines $name $CHANNEL_BEACON)) {
        let serial = cache-path $name | path join serial.log
        error make {msg: $"the iso's install went (domain-state $name) without ($BEACON_BOOTSTRAP_OK), see ($serial)"}
    }

    virsh start $name | ignore
    vm-renice $name
}

# Waits for chain-done or chain-fail, over http or, when the guest's firewall cuts that, the virtio channel.
def await-chain [name: string, host: record, logs: path]: nothing -> path {
    let start = date now
    mut seen = []
    mut verdicts = []

    while "chain-done" not-in ($seen ++ $verdicts) and "chain-fail" not-in ($seen ++ $verdicts) {
        if (date now) > ($start + $CHAIN_TIMEOUT) { error make {msg: $"no chain-done after ($CHAIN_TIMEOUT), see `dot test shot`"} }
        sleep $POLL
        # read before the beacons: a verdict sent just before a power-off still counts
        let state = domain-state $name
        let now = beacons $host

        for b in ($now | skip ($seen | length)) { print $"dot test: ($b) after ((date now) - $start)" }
        $seen = $now
        $verdicts = channel-lines $name $CHANNEL_BEACON
        let decided = "chain-done" in ($seen ++ $verdicts) or "chain-fail" in ($seen ++ $verdicts)

        if not $decided and $state in $DOMAIN_DOWN {
            let serial = cache-path $name | path join serial.log
            error make {msg: $"the guest went ($state) mid-chain with no verdict, see ($serial)"}
        }
    }

    let tgz = $host.dir | path join upload logs.tgz

    if not ($tgz | path exists) {
        let sent = channel-lines $name $CHANNEL_LOGS | where $it != "" | get --optional 0
        if $sent != null { $sent | decode base64 | save --force --raw $tgz }
    }

    if not ($tgz | path exists) {
        let failed = "chain-fail" in ($seen ++ $verdicts)
        error make {msg: (if $failed {
            "the chain failed before uploading its logs, see `dot test shot`"
        } else {
            "chain-done without a log upload"
        })}
    }

    rm --recursive --force $logs
    mkdir $logs
    ^tar -xzf $tgz -C $logs

    $logs
}

# Every problem in the reported logs, plus notes; a chain stopped before config passes only with its online banner, and
# only with no mirror in reach or under a scenario whose install stage is to stop.
export def vm-verify [logs: path, run: record]: nothing -> record {
    assert ($logs | path join verify.log | path exists) $"vm-verify: no verify.log in ($logs), nothing to judge"
    let state = open --raw ($logs | path join verify.log) | lines | where ($it | str contains "=")
        | parse "{key}={value}" | each {|r| [$r.key $r.value] } | into record
    let stopped = $state.chain_stopped? == "yes"
    let stop_wanted = ($run.stages | get --optional install) == $STAGE_STOPPED
    let stop_accepted = $stopped and ($stop_wanted or $state.mirror_reachable? != "yes")

    let known = invariants-load | get key
    assert ($run.stopped | columns | all { $in in $known }) $"($SCENARIOS): stopped names no invariant: ($run.stopped | columns | str join ' ')"
    let unprobed = $run.expect | columns | where $it not-in $known
    assert ($unprobed | is-empty) $"vm-verify ($run.label): expects rows no probe reports: ($unprobed | str join ' ')"
    let wanted = invariants-load | where want != "any" | reduce --fold {backup_roundtrip: ok} {|i, acc| $acc | insert $i.key $i.want }
        | merge $run.expect | merge (if $stopped { $run.stopped } else { {} })

    let facts = $wanted | items {|key, want|
        let got = $state | get --optional $key
        if $want != "any" and $got != $want { $"($key)=($got), expected ($want)" }
    } | compact

    let escape = ($state.issue_escape? == "yes")
    let banner = if $stopped and not $escape { ["the chain stopped before config with no banner naming a command to get online"] } else { [] }
    let stop = if $stopped and not $stop_accepted {
        ["the chain stopped before config with a package mirror in reach"]
    } else if $stop_wanted and not $stopped {
        ["the chain did not stop before config, the scenario wants it to"]
    } else { [] }
    let reach = if $state.mirror_reachable? == "yes" or $escape { [] } else {
        ["no package mirror reachable and no banner names a command to get online"]
    }

    let lines = glob ($logs | path join "FAILURES.*") | sort | each {|f|
        open --raw $f | lines | where ($it | str trim) != "" | each {|l| {file: ($f | path basename), line: $l} }
    } | flatten

    let allowed = $lines | where {|l| $run.failures_allowed | any {|p| $l.line =~ $p } }
    let unexpected = $lines | where {|l| $l not-in $allowed } | each { $"($in.file): ($in.line)" }
    let stage_log = try { open --raw ($logs | path join stage.log) } catch { "" }

    let stages = if $stopped or $stop_wanted { [] } else {
        $STAGES | each {|s| {stage: $s, want: ($run.stages | get --optional $s | default ok)} }
        | where {|s| not ($stage_log | str contains $"($s.stage): ($s.want)") }
        | each { $"stage ($in.stage) did not end ($in.want), see ($in.stage).log" }
    }

    let status = try { open ($logs | path join $STATUS_FILE) } catch { null }
    let errors = if $status == null {
        [$"no ($STATUS_FILE) from dot status --json"]
    } else if $status.errors > 0 {
        [$"dot status: ($status.errors) errors in the last run ($status.last_run)"]
    } else {
        []
    }
    let errors_allowed = ($allowed | is-not-empty) and ($unexpected | is-empty) and $status != null
    let checks = if $status == null { [] } else { $status.checks | where level == "FAIL" | each { $"dot status: ($in.check): ($in.text)" } }
    let soft = $unexpected ++ (if $errors_allowed { [] } else { $errors })
    let allowed_notes = ($allowed | each { $"allowed: ($in.file): ($in.line)" }) ++ (if $errors_allowed { $errors } else { [] })

    {
        problems: ($facts ++ $banner ++ $stop ++ $reach ++ $stages ++ (if $stop_accepted { [] } else { $soft }))
        notes: ((if $stop_accepted { ["the chain stopped before config with its banner"] ++ $soft } else { [] }) ++ $allowed_notes ++ $checks)
    }
}

# A dry run's lines: the plan, the network, virt-install and the snapshot edits, with nothing written.
export def vm-plan-lines [run: record, name: string]: nothing -> list<string> {
    assert ($run.label != "") "vm-plan-lines: a plan of a run without a name"
    let net = run-network $name $run
    let read = {|p| let f = $REPO | path join $p; if ($f | path exists) { open --raw $f } else { null } }

    [
        $"dot test: plan ($run.label): ($run | reject label | to nuon)"
        $"dot test: network ((vm-network-command $net) | str join ' ')"
        $"dot test: virt-install ((virt-install-args $name $run $net) | str join ' ')"
        ...(vm-snapshot-edits $run $read | each { $"dot test: snapshot edits ($in.path)" })
    ]
}

# A failed run's vm: kept for inspection, else destroyed, as the next run of a series reuses its name.
def vm-failed-leave [name: string, keep: bool]: nothing -> nothing {
    if not $keep { vm-destroy $name; return }
    print --stderr $"dot test: the vm stays for inspection, remove it with: dot test destroy --name ($name)"
}

# Installs a fresh vm through the whole chain under one run's scenarios and verifies it; a failure keeps it if keep.
def vm-run [name: string, iso: path, run: record, user: string, master: bool, keep: bool]: nothing -> nothing {
    assert ($run.label !~ '/') $"vm-run: the logs dir is named after the run: ($run.label)"
    print $"dot test: run ($run.label) on ($run.platform) as ($run.profile)"
    vm-destroy $name

    let outcome = try {
        let host = host-start $name
        let net = run-network $name $run $host.port

        network-start $name $net
        let bundle = if $master { null } else { snapshot-bundle $name $run }
        bootstrap $name $iso $host $bundle $run $net $user
        {logs: (await-chain $name $host (cache-dir $name | path join logs $run.label))}
    } catch {|e| {error: $e} }

    processes-stop $name [socat]
    network-stop $name

    if $outcome.error? != null {
        vm-failed-leave $name $keep
        error make $outcome.error
    }

    let logs = $outcome.logs
    print $"dot test: logs in ($logs)"
    let verdict = vm-verify $logs $run
    for n in $verdict.notes { print $"dot test: note: ($n)" }

    if ($verdict.problems | is-not-empty) {
        vm-failed-leave $name $keep
        error make {msg: ($verdict.problems | str join "\n")}
    }

    vm-destroy $name
    print $"dot test: ($run.label): chain succeeded"
}

# The runs `scenario` names, one fresh vm each; `master` takes GitHub master, not a snapshot; `dry` prints the plan.
export def vm-test [
    name: string
    iso: any
    scenario: string
    platform: any
    profile: any
    user: string
    master: bool
    dry: bool
]: nothing -> nothing {
    assert ($user != "") "vm-test: the install needs a user name"
    if $name !~ $VM_NAME { error make {msg: $"vm name ($name | to nuon): letters, digits, dots, dashes and underscores only"} }
    let runs = vm-scenario-plan $scenario $platform $profile
    let edited = $runs | where { ($in.extra_packages | is-not-empty) or ($in.replace | is-not-empty) } | get label

    if $master and ($edited | is-not-empty) { error make {msg: $"--master has no snapshot to edit for ($edited | str join ' ')"} }
    # dig resolves the mirror for a run blocking it, a dry run's plan too; git-lfs packs a snapshot's lfs objects
    if ($runs | any { $LSCK0 in $in.network.block }) and (which dig | is-empty) { error make {msg: "dig missing"} }
    if $dry { for r in $runs { vm-plan-lines $r $name | each { print $in } | ignore }; return }

    for t in ([virt-install virsh socat xorriso curl passt pasta] ++ (if $master { [] } else { [git-lfs] })) {
        if (which $t | is-empty) { error make {msg: $"($t) missing"} }
    }

    let iso = if $iso == null { iso-latest } else { $iso }
    if not ($iso | path exists) { error make {msg: $"no iso at ($iso)"} }
    if ($runs | length) == 1 { vm-run $name $iso $runs.0 $user $master true; return }
    let last = ($runs | length) - 1

    let results = $runs | enumerate | each {|it|
        let r = $it.item
        let problem = try { vm-run $name $iso $r $user $master ($it.index == $last); null } catch {|e| $e.msg }
        if $problem != null { print --stderr $"dot test: ($r.label) failed:\n($problem)" }
        {label: $r.label, problem: $problem}
    }

    let failed = $results | where problem != null
    for r in $results { print $"dot test: ($r.label): (if $r.problem == null { 'ok' } else { 'failed' })" }
    if ($failed | is-not-empty) { error make {msg: $"($failed | length) of ($results | length) runs failed: ($failed | get label | str join ' ')"} }
}
