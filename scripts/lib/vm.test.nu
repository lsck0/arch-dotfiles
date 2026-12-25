#!/usr/bin/env -S nu --no-config-file
# Scenario plans and refusals, the network and teardown they plan, a dry run writing nothing, and vm-verify by logs.
use vm.nu [
    vm-scenario-plan vm-snapshot-edits vm-verify vm-homelab vm-network vm-network-command
    vm-processes vm-plan-lines vm-pool-target vm-pools-owned vm-pools-stale
]
use ../../platforms/homelab.nu [HOMELAB]
use state.nu [xdg]
use invariants.nu [invariants-load]
use std/assert

const REPO = path self ../..
const HOST = {lan: ["192.168.178.0/24"], lab: $HOMELAB.subnets, home_dns: $HOMELAB.router}
const STAGES_OK = "install: ok\nconfig: ok\n"
const STAGES_PLANTED = "install: failed, see install.log\nconfig: ok\n"
const STAGES_STOPPED = "install: failed, see install.log\ninstall: failed, see install.log\ninstall: failed, see install.log\n"

def plan [spec: string, platform: any, profile: any]: nothing -> any {
    try { vm-scenario-plan $spec $platform $profile } catch { null }
}

# Every fixed invariant at its wanted value, then the case's facts, FAILURES files, stage log and status.
def logs-write [dir: path, facts: record, failures: record, stage: string, errors: int]: nothing -> nothing {
    rm --recursive --force $dir
    mkdir $dir

    let fixed = invariants-load | where want != "any"
        | reduce --fold {backup_roundtrip: ok, chain_stopped: no} {|i, acc| $acc | insert $i.key $i.want }
        | merge $facts

    $fixed | items {|k, v| $"($k)=($v)" } | str join "\n" | save ($dir | path join verify.log)
    $failures | items {|f, lines| $lines | str join "\n" | save ($dir | path join $f) } | ignore
    $stage | save ($dir | path join stage.log)
    {errors: $errors, last_run: test, checks: []} | to json | save ($dir | path join status.json)
}

def verify-cases []: nothing -> nothing {
    let dir = mktemp --directory
    let off_home = (vm-scenario-plan off-home null null).0
    let pkg_fail = (vm-scenario-plan pkg-fail null null).0
    let no_tor = (vm-scenario-plan no-tor null null).0
    let away = {home_network: no, mirror_reachable: yes}

    # stopped offline after install-stop's disarm: no next stage, disk key and passwordless sudo gone
    let stopped = {
        home_network: no, mirror_reachable: no, issue_escape: yes, chain_stopped: yes, stage_armed: no
        sudo_passwordless: no, keyfile_present: no, luks_keyslots: 1, secure_boot: pending, setup_mode: pending
        pdf_queue: n/a, sshd_installed: no
    }

    let stopped_failures = {"FAILURES.install": ["system layer: pacman: failed retrieving file 'core.db' from archlinux.org"]}
    # a wired nic is home on the vm platform and luca-pc (vm.nu home-expect), never on a laptop
    let planted = {home_network: yes, mirror_reachable: yes, planted_dropped: yes}
    let home_vm = (vm-scenario-plan home null null).0
    let home_pc = (vm-scenario-plan home luca-pc null).0
    let home_laptop = (vm-scenario-plan home luca-notebook null).0
    let new_name = "(a name new since the last weekly build arrives with the next one)"
    let unresolvable = {"FAILURES.install": [$"not on the mirror: lsck0-vm-test-unresolvable ($new_name)"]}
    let no_tor_failures = {"FAILURES.install": [$"not on the mirror: lsck0-vm-test-no-tor ($new_name)"]}

    let cases = [
        [name run facts failures stage errors problems];
        [finished $off_home $away {} $STAGES_OK 0 0]
        [stopped $off_home $stopped $stopped_failures $STAGES_STOPPED 2 0]
        [stopped-unwanted $off_home ($stopped | merge {mirror_reachable: yes}) {} $STAGES_STOPPED 0 1]
        [stopped-wanted ($off_home | merge {stages: {install: stopped}}) ($stopped | merge {mirror_reachable: yes})
            $stopped_failures $STAGES_STOPPED 2 0]
        [not-stopped-wanted ($off_home | merge {stages: {install: stopped}}) $away {} $STAGES_OK 0 1]
        [stopped-still-armed $off_home ($stopped | merge {stage_armed: yes, sudo_passwordless: yes, keyfile_present: yes, luks_keyslots: 2})
            $stopped_failures $STAGES_STOPPED 2 4]
        [stopped-unmarked $off_home ($stopped | merge {chain_stopped: no}) $stopped_failures $STAGES_STOPPED 2 8]
        [stopped-no-banner $off_home ($stopped | merge {issue_escape: no}) $stopped_failures $STAGES_STOPPED 2 2]
        [offline $off_home {home_network: no, mirror_reachable: no, issue_escape: no} {} $STAGES_OK 0 1]
        [errors $off_home $away {} $STAGES_OK 1 1]
        [at-home $off_home {home_network: yes, mirror_reachable: yes} {} $STAGES_OK 0 1]
        [home-wired-desktop $home_pc {home_network: yes, mirror_reachable: yes} {} $STAGES_OK 0 0]
        [home-wired-vm $home_vm {home_network: yes, mirror_reachable: yes} {} $STAGES_OK 0 0]
        [home-wired-vm-not-home $home_vm {home_network: no, mirror_reachable: yes} {} $STAGES_OK 0 1]
        [home-wired-laptop-never-home $home_laptop {home_network: no, mirror_reachable: yes} {} $STAGES_OK 0 0]
        [home-wired-laptop-wrongly-home $home_laptop {home_network: yes, mirror_reachable: yes} {} $STAGES_OK 0 1]
        [no-config $off_home $away {} "install: ok\n" 0 1]
        [pkg-fail $pkg_fail $planted $unresolvable $STAGES_PLANTED 1 0]
        [pkg-fail-not-planted $pkg_fail ($planted | merge {planted_dropped: no}) {} "install: ok\nconfig: ok\n" 0 2]
        [pkg-fail-other-failure $pkg_fail $planted
            {"FAILURES.install": ($unresolvable."FAILURES.install" | append "base/sshd: unit sshd.service failed")} $STAGES_PLANTED 1 2]
        [pkg-fail-config-failed $pkg_fail $planted $unresolvable "install: failed, see install.log\nconfig: failed, see config.log\n" 1 1]
        [no-tor $no_tor ($planted | merge {tor_installed: no}) $no_tor_failures $STAGES_PLANTED 1 0]
        [no-tor-installed $no_tor ($planted | merge {tor_installed: yes}) $no_tor_failures $STAGES_PLANTED 1 1]
    ]

    for c in $cases {
        logs-write $dir $c.facts $c.failures $c.stage $c.errors
        let found = vm-verify $dir $c.run | get problems
        assert equal ($found | length) $c.problems $"verify ($c.name): ($found | to nuon), wants ($c.problems) problems"
    }

    rm --recursive --force $dir
}

# off-home and public-mirror plan base/networkmanager's lab subnets, by default the lab's own, not a list of their own.
def network-cases []: nothing -> nothing {
    let lab = vm-homelab [luca-notebook]
    assert ($lab.subnets == $HOMELAB.subnets and $lab.dns == $HOMELAB.router) $"vm-homelab: ($lab | to nuon)"
    assert equal (vm-homelab [vm]).subnets [] "vm-homelab [vm]: the vm platform names no lab"

    let cases = [
        [spec block dns forward ipv4_only];
        [home [] $HOMELAB.router true false]
        [off-home ($HOST.lan ++ $HOST.lab) "9.9.9.9" false true]
        [public-mirror $HOST.lab "9.9.9.9" false false]
        [notebook-2026-10-30 ($HOST.lan ++ $HOST.lab) "9.9.9.9" false true]
    ]

    for c in $cases {
        let net = vm-network (vm-scenario-plan $c.spec null null).0 $HOST | merge {host_port: 8765, socket: /s, pidfile: /p}
        let argv = vm-network-command $net
        let inner = $argv | last

        let got = {
            block: $net.block, dns: $net.dns, forward: ($inner | str contains $"--dns-host ($c.dns)")
            ipv4_only: ($inner | str contains " -4 ")
        }

        let want = {block: $c.block, dns: $c.dns, forward: $c.forward, ipv4_only: $c.ipv4_only}
        assert equal $got $want $"network ($c.spec): ($got | to nuon), wants ($want | to nuon)"
        for b in $c.block { assert ($inner | str contains $"unreachable ($b)") $"network ($c.spec): ($b) not unreachable" }
        assert equal ($argv | first 2) [nice -n] $"network ($c.spec): pasta not at low priority: ($argv | to nuon)"
        assert not ($inner | str contains " -P ") $"network ($c.spec): passt writes a pidfile, it is pid 1 in pasta's namespace"
    }
}

# Every process a run starts outside libvirt has a way to be stopped by name, under the vm's own cache dir.
def processes-cases []: nothing -> nothing {
    let name = "vm-test-unit"
    let dir = xdg cache vm-test $name
    let procs = vm-processes $name

    assert equal ($procs | get what | sort) [passt pasta socat] $"vm-processes: ($procs | get what | to nuon)"

    for p in $procs {
        assert ($p.pattern | str contains $dir) $"vm-processes ($p.what): ($p.pattern) is not this vm's"
        assert ($p.pidfile == null or ($p.pidfile | str starts-with $dir)) $"vm-processes ($p.what): ($p.pidfile)"
    }

    assert not ($procs | where what in [socat pasta] | any { $in.pidfile == null }) "socat and pasta need pidfiles"
}

# Teardown takes the vm's own transient pools and those virt-install left on vm-test's dirs, never another's.
def pool-cases []: nothing -> nothing {
    let xml = "<pool type='dir'>
  <name>vm-test</name>
  <source>
  </source>
  <target>
    <path>/home/u/.cache/vm-test</path>
    <permissions>
      <mode>0755</mode>
    </permissions>
  </target>
</pool>"

    assert equal (vm-pool-target $xml) "/home/u/.cache/vm-test" "vm-pool-target"
    assert equal (vm-pool-target "<pool type='rbd'><name>ceph</name><source/></pool>") "" "vm-pool-target, no target"
    assert equal (vm-pool-target "") "" "vm-pool-target, pool gone"

    let pools = [
        [name path];
        [vm-test /home/u/.cache/vm-test]
        [archlinux-test /home/u/.cache/vm-test/archlinux-test]
        [vm-test-archlinux-test-0 /home/u/isos]
        [vm-test-other-0 /home/u/other]
        [gnome-boxes /home/u/.local/share/gnome-boxes/images]
        [archlinux-test-1 /home/u/archlinux-test]
    ]

    let dirs = ["/home/u/.cache/vm-test/archlinux-test" "/home/u/.cache/vm-test"]
    let got = vm-pools-owned $pools archlinux-test $dirs

    assert equal $got [vm-test archlinux-test vm-test-archlinux-test-0] $"vm-pools-owned: ($got | to nuon)"

    let here = $env.FILE_PWD
    let stale = [
        [name path];
        [vmtest-lsck0 /nonexistent/vmtest-lsck0]
        [vm-test-old-0 /nonexistent/isos]
        [vm-test-live-0 $here]
        [vm-test-norbd ""]
        [gnome-boxes /nonexistent/gnome-boxes]
    ]
    let pruned = vm-pools-stale $stale
    assert equal $pruned [vmtest-lsck0 vm-test-old-0] $"vm-pools-stale: ($pruned | to nuon)"
}

# A dry run plans every run and writes nothing, not even the vm's cache dir.
def dry-cases []: nothing -> nothing {
    let name = $"vm-test-dry-(random chars --length 8)"
    let dir = xdg cache vm-test $name
    let lines = vm-scenario-plan "home,pkg-fail" null null | each { vm-plan-lines $in $name } | flatten

    assert ($lines | any { str contains "snapshot edits platforms/vm.nuon" }) $"dry run: ($lines | to nuon)"
    if ($dir | path exists) { rm --recursive --force $dir; error make {msg: $"dry run wrote ($dir)"} }
}

def main [] {
    let cases = [
        [spec platform profile runs label run_platform run_profile blocks home_network];
        [home null null 1 home vm luca false true]
        [off-home null null 1 off-home vm luca true false]
        ["off-home,public-mirror" null custom 1 "off-home+public-mirror" vm custom true false]
        [notebook-2026-10-30 null null 1 notebook-2026-10-30 luca-notebook luca true false]
        [notebook-2026-10-30 vm null 1 notebook-2026-10-30 vm luca true false]
        ["pkg-fail,no-tor" null null 1 "pkg-fail+no-tor" vm luca false true]
        ["home,off-home" null null null null null null null null]
        [secrets-locked null custom null null null null null null]
        ["all,home" null null null null null null null null]
        [bogus null null null null null null null null]
        ["" null null null null null null null null]
    ]

    for c in $cases {
        let runs = plan $c.spec $c.platform $c.profile

        if $c.runs == null {
            assert equal $runs null $"($c.spec | to nuon): planned, wants a refusal"
            continue
        }

        assert ($runs != null and ($runs | length) == $c.runs) $"($c.spec | to nuon): ($runs | length) runs, wants ($c.runs)"
        let r = $runs.0
        let got = [$r.label $r.platform $r.profile ($r.network.block | is-not-empty) $r.answers.home_network]
        let want = [$c.label $c.run_platform $c.run_profile $c.blocks $c.home_network]

        assert equal $got $want $"($c.spec | to nuon): ($got | to nuon), wants ($want | to nuon)"
    }

    let planted = (vm-scenario-plan "pkg-fail,no-tor" null null).0
    assert equal $planted.stages {install: failed} $"pkg-fail,no-tor: stages ($planted.stages | to nuon)"
    assert equal ($planted.failures_allowed | length) 3 $"pkg-fail,no-tor: allows ($planted.failures_allowed | to nuon)"
    assert equal (vm-scenario-plan home null null).0.stages {} "home expects stages other than ok"

    let read = {|p| let f = $REPO | path join $p; if ($f | path exists) { open --raw $f } else { null } }
    let all = vm-scenario-plan all null null

    assert ($all | where label == home | is-not-empty) "all has no home run"

    for r in $all {
        let edits = try { vm-snapshot-edits $r $read } catch {|e| error make {msg: $"($r.label): ($e.msg)"} }
        let wanted = ($r.extra_packages | is-not-empty | into int) + ($r.replace | length)

        assert equal ($edits | length) $wanted $"($r.label): ($edits | length) edits, wants ($wanted)"

        for e in $edits {
            assert not equal $e.text (do $read $e.path) $"($r.label): ($e.path) unchanged"
        }
    }

    verify-cases
    network-cases
    processes-cases
    pool-cases
    dry-cases
    assert not (open --raw ($REPO | path join scripts lib vm.nu) | str contains "sudo") "vm.nu calls sudo, dot test run runs as the user"
}
