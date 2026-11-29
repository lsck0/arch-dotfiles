#!/usr/bin/env -S nu --no-config-file
# Table cases for the package gate and the hold on dependents: pure records in, reasons and pending lines out, then
# pipeline-apply's scheduler over rows that run nothing; what is absent and which link sources are alive against fake
# tools first on PATH.
use pipeline.nu [packages-gate packages-absent links-alive module-held pending-lines pending-network pipeline-apply modules-gone secrets-stamp lib-stamp barriers-run input-converged]
use modules.nu [modules-eval]
use module.nu [step]
use cause.nu [cause-hint]
use online.nu [OFFLINE_PENDING DNS_TLS_PENDING remote-pending]
use std/assert

const MISSING_HINT = "dot apply --packages"
# any commit id: the gitlink an enclosing repo records for a submodule checkout
const SUBMODULE_COMMIT = "0123456789abcdef0123456789abcdef01234567"

def gate-cases []: nothing -> nothing {
    let declared = [
        [id pacman flatpak nix];
        [a/none [] [] []]
        [a/installed [bash] [] []]
        [a/pacman [bash sbctl] [] []]
        [a/flatpak [] [org.example.App] []]
        [a/nix [bash] [] [devenv]]
    ]
    let absent = {pacman: [sbctl], flatpak: [org.example.App], nix: [devenv]}
    let gate = packages-gate $declared $absent
    let cases = [
        [id wants];
        [a/none null]
        [a/installed null]
        [a/pacman $"packages missing: sbctl; ($MISSING_HINT)"]
        [a/flatpak $"packages missing: org.example.App; ($MISSING_HINT)"]
        [a/nix $"packages missing: devenv; ($MISSING_HINT)"]
    ]
    for c in $cases {
        let got = $gate | get --optional $c.id
        assert equal $got $c.wants $"gate ($c.id): got ($got | to nuon), wants ($c.wants | to nuon)"
    }
    assert equal (packages-gate $declared {pacman: [], flatpak: [], nix: []}) {} "gate: nothing absent still holds a module"
}

def held-cases []: nothing -> nothing {
    let done = {b/ok: ok, b/failed: failed, b/pending: pending}
    let cases = [
        [name m wants];
        ["no deps" {id: x, deps: [], pending: null} null]
        ["dep ok" {id: x, deps: [b/ok], pending: null} null]
        ["dep outside the run" {id: x, deps: [b/elsewhere], pending: null} null]
        ["dep failed" {id: x, deps: [b/ok b/failed], pending: null} "waits on b/failed (failed)"]
        ["dep pending" {id: x, deps: [b/pending], pending: null} "waits on b/pending (pending)"]
        ["own packages first" {id: x, deps: [b/failed], pending: "packages missing: y"} "packages missing: y"]
        ["row without the fields" {id: x} null]
    ]
    for c in $cases {
        let got = module-held $c.m $done
        assert equal $got $c.wants $"held ($c.name): got ($got | to nuon), wants ($c.wants | to nuon)"
    }
}

# The VM's chain end: core/cli offline, four modules behind it and two behind those; a hold on packages is no network's.
def pending-network-cases []: nothing -> nothing {
    let lines = [
        $"core/cli: ($DNS_TLS_PENDING)"
        "core/tmux: waits on core/cli (pending)"
        "core/wallust: waits on core/cli (pending)"
        "core/btop: waits on core/wallust (pending)"
        "core/yazi: waits on core/wallust (pending), base/x (failed)"
        "base/tor: packages missing: tor"
        "core/z: waits on base/tor (pending)"
        $"core/fetch: (remote-pending 'returned error: 503')"
    ]
    let got = pending-network $lines
    let wants = {
        offline: [$"core/cli: ($DNS_TLS_PENDING)" $"core/fetch: (remote-pending 'returned error: 503')"]
        waiting: [core/tmux core/wallust core/btop core/yazi]
    }
    assert equal $got $wants $"pending-network: got ($got | to nuon)"
    assert equal (pending-network ["base/tor: packages missing: tor"]) {offline: [], waiting: []} "pending-network: no network hold"
    assert equal (pending-network []) {offline: [], waiting: []} "pending-network: nothing pending"
}

def pending-lines-cases []: nothing -> nothing {
    let earlier = ["a/old: packages missing: x" "a/other: packages missing: y"]
    let results = [{id: a/old, ok: true, pending: null} {id: a/new, ok: true, pending: "waits on a/old (failed)"}]
    # dependents an earlier run held behind a failure, not planned by this partial one
    let holds = [
        "c/one: waits on b/fixed (failed)"
        "c/two: waits on b/fixed (failed), b/broken (failed)"
        "c/three: waits on b/elsewhere (pending)"
        "c/four: waits on b/held (pending)"
        "c/five: packages missing: z; dot apply --packages"
    ]
    let partial = [{id: b/fixed, ok: true, pending: null} {id: b/broken, ok: false, pending: null} {id: b/held, ok: true, pending: "packages missing: q"}]
    let cases = [
        [name earlier results full planned wants];
        ["full run replaces" $earlier $results true [a/old a/new] ["a/new: waits on a/old (failed)"]]
        ["partial keeps the rest" $earlier $results false [a/old a/new] ["a/other: packages missing: y" "a/new: waits on a/old (failed)"]]
        [
            "partial drops holds on modules now ok" $holds $partial false [b/fixed b/broken b/held]
            ["c/two: waits on b/fixed (failed), b/broken (failed)" "c/three: waits on b/elsewhere (pending)" "c/four: waits on b/held (pending)" "c/five: packages missing: z; dot apply --packages" "b/held: packages missing: q"]
        ]
    ]
    for c in $cases {
        let got = pending-lines $c.earlier $c.planned $c.results $c.full
        assert equal $got $c.wants $"pending lines ($c.name): got ($got | to nuon), wants ($c.wants | to nuon)"
    }
    # root's config stage plans every module but the early ones, whose lines the install stage wrote just before
    let staged = ["base/pacman: pending, offline" "a/old: packages missing: x"]
    let got = pending-lines $staged [a/old a/new] $results true [base/pacman]
    let wants = ["base/pacman: pending, offline" "a/new: waits on a/old (failed)"]
    assert equal $got $wants $"pending lines full with keep: got ($got | to nuon), wants ($wants | to nuon)"
}

# A fresh dir of executables, each a sh script, for the front of PATH.
def tools-fake [dir: path, scripts: record]: nothing -> path {
    mkdir $dir
    $scripts | items {|name, body|
        let file = $dir | path join $name
        $"#!/bin/sh\n($body)\n" | save --force $file
        ^chmod +x $file
    } | ignore
    $dir
}

# pacman -T answers the names not installed, -Qg "<group> <member>" for each group with a member installed
const PACMAN_FAKE = 'case "$1" in
-T) shift; for n; do case "$n" in bash|base-devel) ;; *) echo "$n" ;; esac; done ;;
-Qg) shift; for n; do [ "$n" = xorg ] && echo "xorg xorg-server" || echo "error: group $n was not found" >&2; done ;;
*) exit 2 ;;
esac'

def absent-cases [work: path]: nothing -> nothing {
    let declared = [
        [id pacman flatpak nix];
        [p/a [bash sbctl xorg gnome] [org.example.Here org.example.Gone] [devenv]]
        [p/b [base-devel] [] [ripgrep]]
    ]
    let listing = {
        pacman: $PACMAN_FAKE
        flatpak: 'printf "org.example.Here\n"'
        nix: 'printf "{\"elements\": {\"devenv\": {}}}\n"'
    }
    let failing = {pacman: $PACMAN_FAKE, flatpak: 'echo "flatpak: no session bus" >&2; exit 1', nix: 'echo "cannot connect to socket at /nix/var/nix/daemon-socket/socket" >&2; exit 1'}
    let cases = [
        [name tools wants];
        ["a group counts when any member is installed" $listing {pacman: [sbctl gnome], flatpak: [org.example.Gone], nix: [ripgrep]}]
        ["a failing listing misses every name of its kind" $failing {pacman: [sbctl gnome], flatpak: [org.example.Here org.example.Gone], nix: [devenv ripgrep]}]
        ["a missing tool misses every name of its kind" {pacman: $PACMAN_FAKE} {pacman: [sbctl gnome], flatpak: [org.example.Here org.example.Gone], nix: [devenv ripgrep]}]
    ]
    for c in ($cases | enumerate) {
        # PATH holds the fakes alone, so a real flatpak or nix never answers
        let fakes = tools-fake ($work | path join $"absent-($c.index)") $c.item.tools
        let got = with-env {PATH: [$fakes]} { packages-absent $declared }
        assert equal $got $c.item.wants $"absent \(($c.item.name)\): got ($got | to nuon), wants ($c.item.wants | to nuon)"
    }
    assert equal (packages-absent ($declared | update pacman [] | update flatpak [] | update nix [])) {pacman: [], flatpak: [], nix: []} "absent: nothing declared misses a name"
}

def alive-cases [work: path]: nothing -> nothing {
    let there = $work | path join there
    touch $there
    let gone = $work | path join gone
    let wants = {$there: true, $gone: false}
    # a batch that answers too few, one that hangs past the probe's bound: each source is probed on its own
    let shells = [
        [name body];
        ["short batch" 'echo y']
        ["batch timed out" 'sleep 30']
    ]
    for s in ($shells | enumerate) {
        let fakes = tools-fake ($work | path join $"alive-($s.index)") {sh: $s.item.body}
        let got = with-env {PATH: [$fakes ...$env.PATH]} { links-alive [$there $gone] }
        assert equal $got $wants $"links alive \(($s.item.name)\): got ($got | to nuon), wants ($wants | to nuon)"
    }
    let got = links-alive [$there $gone]
    assert equal $got $wants $"links alive \(one batch\): got ($got | to nuon), wants ($wants | to nuon)"
    assert equal (links-alive []) {} "links alive: no sources answers something"
}

# rows that are no native module (ok, nothing run) or carry a plan error (failed): the scheduler alone decides
def row [id: string, after: list<string>, --deps: list<string> = [], --pending: string, --error: string]: nothing -> record {
    {
        id: $id, dir: "/nonexistent", after: $after, deps: $deps, level: 0, serial: false, lock: null, cfg: {}, options: {}
        force: false
        native: ($error != null), skipped: false, input: "", prev: [], actions: [], error: $error, pending: $pending
    }
}

def apply-cases []: nothing -> nothing {
    let planned = [
        (row g/fine [])
        (row g/nopkg [] --pending "packages missing: sbctl; dot apply --packages")
        (row g/broken [] --error "plan: boom")
        (row g/broken-nopkg [] --error "plan: no tool yet" --pending "packages missing: tool; dot apply --packages")
        (row g/uses-nopkg [g/nopkg] --deps [g/nopkg])
        (row g/uses-broken [g/broken] --deps [g/broken])
        (row g/chain [g/uses-nopkg] --deps [g/uses-nopkg])
        (row g/uses-fine [g/fine] --deps [g/fine])
        # a group order alone, no dependency: runs even after a failure
        (row h/ordered [g/broken g/nopkg])
    ]
    let failures = mktemp --tmpdir dot-pipeline-test-XXXXXX
    let results = with-env {FAILURES_FILE: $failures} { pipeline-apply {platform: {}} $planned link 2 } | reduce --fold {} {|r, acc| $acc | insert $r.id $r }
    # one line per failed module, the dependents of a failure pending, not failed
    let lines = open --raw $failures | lines
    rm --force $failures
    # a held module that also failed to evaluate reports both
    assert equal ($lines | sort) ["g/broken link/eval: plan: boom" "g/broken-nopkg link/eval: plan: no tool yet"] $"FAILURES lines: ($lines | to nuon)"
    let cases = [
        [id ok pending];
        [g/fine true false]
        [g/nopkg true true]
        [g/broken false false]
        [g/broken-nopkg false true]
        [g/uses-nopkg true true]
        [g/uses-broken true true]
        [g/chain true true]
        [g/uses-fine true false]
        [h/ordered true false]
    ]
    for c in $cases {
        let r = $results | get --optional $c.id
        assert not equal $r null $"apply ($c.id): no result"
        if $r.ok != $c.ok or ($r.pending != null) != $c.pending {
            error make {msg: $"apply ($c.id): ok ($r.ok) pending ($r.pending | to nuon), wants ok ($c.ok) pending ($c.pending)"}
        }
    }
}

# A real module dir: hang leaves a setsid'd grandchild (its pid in a file) and blocks; mark touches a file; its link
# verb blocks when evaluated with hang = true.
const FAKE_MODULE = 'use module.nu *
export def link [cfg: record] { if $cfg.hang { ^sleep 300 }; [] }
export def hang [pidfile: string] { ^sh -c $"setsid sleep 300 & echo $! > ($pidfile); sleep 300" }
export def mark [file: string] { touch $file }
export def hold [file: string] { date now | into int | save $"($file).start"; ^sleep 1; date now | into int | save $"($file).end" }
export def refuse [code: string] { error make {msg: $"git fetch of https://example.invalid failed: fatal: unable to access: The requested URL returned error: ($code)"} }
'
const STEP_BOUND = 2sec
const EVAL_BOUND = 3sec
# the bound, TERM's grace, then the scheduler's poll: a hung step returns well within this
const STEP_WAIT_MAX = 15sec

def fake-module [work: path, name: string]: nothing -> path {
    let dir = $work | path join $name
    mkdir $dir
    $FAKE_MODULE | save --force ($dir | path join mod.nu)
    $dir
}

def native-row [id: string, dir: path, actions: list<record>, --deps: list<string> = [], --lock: string]: nothing -> record {
    {
        id: $id, dir: $dir, after: $deps, deps: $deps, level: 0, serial: false, lock: $lock, cfg: {}, options: {}, force: false
        native: true, skipped: false, input: "input", prev: [], actions: $actions, error: null, pending: null
    }
}

def step-action [id: string, decl: record]: nothing -> record {
    {module: $id, kind: step, target: $decl.target, reason: "", decl: $decl, before: null, after: null}
}

def apply-native [work: path, rows: list<record>, probe: string]: nothing -> record {
    let failures = $work | path join failures
    "" | save --force $failures
    let results = with-env {FAILURES_FILE: $failures, XDG_STATE_HOME: ($work | path join state), DOT_NETWORK_PROBE_URL: $probe, DOT_RUN_ID: ""} {
        pipeline-apply {platform: {facts: {homelab: false}}, layer: user, repo: $work} $rows link 2
    }
    {results: ($results | reduce --fold {} {|r, acc| $acc | insert $r.id $r }), failures: (open --raw $failures | lines)}
}

def pid-alive [pid: string]: nothing -> bool { ($"/proc/($pid)" | path exists) }

def step-timeout-cases [work: path]: nothing -> nothing {
    let dir = fake-module $work timeout
    let pidfile = $work | path join grandchild.pid
    let start = date now
    let run = apply-native $work [(native-row t/hang $dir [(step-action t/hang (step hang $pidfile --timeout $STEP_BOUND))])] "file:///"
    let took = (date now) - $start
    let r = $run.results | get t/hang
    assert ($took <= $STEP_WAIT_MAX) $"step timeout: returned after ($took), wants within ($STEP_WAIT_MAX)"
    assert not $r.ok "step timeout: a hung step counted ok"
    let wants = $"timed out after ($STEP_BOUND)"
    assert ($r.error | str contains $wants) $"step timeout: error ($r.error | to nuon), wants it to say ($wants)"
    assert equal (cause-hint $r.error | get --optional class) "timeout" $"step timeout: ($r.error | to nuon) is no timeout class in HINTS"
    if ($run.failures | length) != 1 or not ($run.failures.0 | str starts-with "t/hang link/step hang: ") {
        error make {msg: $"step timeout: FAILURES lines ($run.failures | to nuon)"}
    }
    let pid = try { open --raw $pidfile | str trim } catch { "" }
    assert not equal $pid "" "step timeout: the step never started its grandchild"
    if (pid-alive $pid) { ^kill -KILL $pid; error make {msg: $"step timeout: the setsid'd grandchild ($pid) outlived the timeout"} }
}

# Two holders of one lock never overlap; a module without it starts beside the first, where serial would wait.
def lock-cases [work: path]: nothing -> nothing {
    let dir = fake-module $work lock
    let span_of = {|name| let f = $work | path join $name; {start: (open --raw $"($f).start" | into int), end: (open --raw $"($f).end" | into int)} }
    let rows = [a b c] | each {|n|
        let id = $"l/($n)"
        let action = step-action $id (step hold ($work | path join $n))
        if $n == "c" { native-row $id $dir [$action] } else { native-row $id $dir [$action] --lock rustup }
    }
    let run = apply-native $work $rows "file:///"
    assert equal $run.failures [] $"lock: FAILURES lines ($run.failures | to nuon)"
    let a = do $span_of a
    let b = do $span_of b
    let c = do $span_of c
    assert (($a.end <= $b.start) or ($b.end <= $a.start)) $"lock: holders of one lock overlapped: a ($a | to nuon), b ($b | to nuon)"
    assert ($c.start < ([$a.end $b.end] | math min)) $"lock: the unlocked module waited on the lock: c ($c | to nuon)"
}

def network-cases [work: path]: nothing -> nothing {
    let dir = fake-module $work network
    let marker = $work | path join downloaded
    let reachable = $work | path join reachable
    touch $reachable
    let rows = [
        (native-row n/fetch $dir [(step-action n/fetch (step mark $marker --network))])
        (native-row n/uses $dir [] --deps [n/fetch])
    ]
    let offline = apply-native $work $rows $"file://($work)/unreachable"
    let fetch = $offline.results | get n/fetch
    assert ($fetch.ok and $fetch.pending == $OFFLINE_PENDING) $"network offline: ok ($fetch.ok) pending ($fetch.pending | to nuon), wants ok and ($OFFLINE_PENDING)"
    assert not ($marker | path exists) "network offline: the step ran without the network"
    assert ($offline.failures | is-empty) $"network offline: FAILURES lines ($offline.failures | to nuon)"
    let uses = $offline.results | get n/uses
    assert equal $uses.pending "waits on n/fetch (pending)" $"network offline: the dependent's pending is ($uses.pending | to nuon)"
    let lines = pending-lines [] [n/fetch n/uses] ($offline.results | values) true
    assert equal $lines [$"n/fetch: ($OFFLINE_PENDING)" "n/uses: waits on n/fetch (pending)"] $"network offline: pending lines ($lines | to nuon)"
    let recorded = open ($work | path join state dotfiles modules n fetch link.nuon)
    assert equal $recorded.input "" "network offline: the module recorded its input, the next apply would skip it"
    let online = apply-native $work $rows $"file://($reachable)"
    let fetch = $online.results | get n/fetch
    assert ($fetch.ok and $fetch.pending == null) $"network online: ok ($fetch.ok) pending ($fetch.pending | to nuon), wants ok, not pending"
    assert ($marker | path exists) "network online: the step did not run"
    assert equal ($online.results | get n/uses | get pending) null "network online: the dependent still waits"
}

def remote-pending-cases []: nothing -> nothing {
    let cases = [
        [name error wants];
        ["git 503" "fatal: unable to access 'https://x/': The requested URL returned error: 503" "the remote answered 503, retried on the next apply"]
        ["rate limit" "curl: (22) The requested URL returned error: 429" "the remote answered 429, retried on the next apply"]
        ["rust client" "Caused by: http status: 502" "the remote answered 502, retried on the next apply"]
        ["uv" "HTTP status server error, status code 503 Service Unavailable" "the remote answered 503, retried on the next apply"]
        ["wget" "ERROR 504: Gateway Time-out." "the remote answered 504, retried on the next apply"]
        ["dns" "fatal: unable to access 'https://x/': Could not resolve host: x" "the remote did not resolve, retried on the next apply"]
        ["docker timeout" "Get \"https://registry.example/v2/\": context deadline exceeded" "the remote timed out, retried on the next apply"]
        ["docker client timeout" "Get \"https://registry.example/v2/\": net/http: request canceled while waiting for connection (Client.Timeout exceeded while awaiting headers)" "the remote timed out, retried on the next apply"]
        ["uv timeout" "error sending request for url (https://pypi.org/simple/jiter/) / cause: operation timed out" "the remote timed out, retried on the next apply"]
        ["git stalled" "fatal: unable to access 'https://x/': Operation too slow. Less than 1024 bytes/sec transferred the last 60 seconds" "the remote timed out, retried on the next apply"]
        ["gone" "Caused by: http status: 404" null]
        ["forbidden" "The requested URL returned error: 403" null]
        ["own failure" "blender -c extension build exited 1" null]
        ["a 500 elsewhere" "wrote 5030 bytes" null]
    ]
    for c in $cases {
        let got = remote-pending $c.error
        assert equal $got $c.wants $"remote pending ($c.name): got ($got | to nuon), wants ($c.wants | to nuon)"
    }
}

def requires-cases [work: path]: nothing -> nothing {
    let dir = fake-module $work requires
    let source = $work | path join fetched
    let marker = $work | path join built
    let rows = [(native-row r/build $dir [(step-action r/build (step mark $marker --requires $source))])]
    let absent = apply-native $work $rows "file:///"
    let build = $absent.results | get r/build
    let wants = $"waits on ($source), not there yet"
    assert ($build.ok and $build.pending == $wants) $"requires absent: ok ($build.ok) pending ($build.pending | to nuon), wants ok and ($wants | to nuon)"
    assert not ($marker | path exists) "requires absent: the step ran without what it requires"
    assert ($absent.failures | is-empty) $"requires absent: FAILURES lines ($absent.failures | to nuon)"
    touch $source
    let present = apply-native $work $rows "file:///"
    assert (($present.results | get r/build | get pending) == null and ($marker | path exists)) "requires present: the step did not run"
}

def remote-cases [work: path]: nothing -> nothing {
    let dir = fake-module $work remote
    let reachable = $work | path join reachable-remote
    touch $reachable
    let rows = [
        (native-row m/outage $dir [(step-action m/outage (step refuse "503" --network))])
        (native-row m/gone $dir [(step-action m/gone (step refuse "404" --network))])
        (native-row m/local $dir [(step-action m/local (step refuse "503"))])
    ]
    let run = apply-native $work $rows $"file://($reachable)"
    let outage = $run.results | get m/outage
    if not $outage.ok or $outage.pending != "the remote answered 503, retried on the next apply" {
        error make {msg: $"remote outage: ok ($outage.ok) pending ($outage.pending | to nuon), wants ok and pending on the 503"}
    }
    assert not ($run.results | get m/gone | get ok) "remote gone: a 404 counted as the remote's outage"
    assert not ($run.results | get m/local | get ok) "remote local: a step without --network turned its 503 into pending"
    let subjects = $run.failures | each { split row " " | first } | sort
    assert equal $subjects [m/gone m/local] $"remote: FAILURES lines ($run.failures | to nuon), wants m/gone and m/local only"
}

def eval-timeout-cases [work: path]: nothing -> nothing {
    let fine = fake-module $work eval-fine
    let hung = fake-module $work eval-hung
    let mods = [{id: e/fine, dir: $fine} {id: e/hung, dir: $hung}]
    let cfgs = {e/fine: {hang: false}, e/hung: {hang: true}}
    let results = with-env {XDG_STATE_HOME: ($work | path join state)} { modules-eval $mods link $cfgs [] --timeout $EVAL_BOUND }
        | reduce --fold {} {|r, acc| $acc | insert $r.id $r }
    assert ($results | get e/fine | get ok) $"eval timeout: the module that returns failed: ($results | get e/fine | get error)"
    let r = $results | get e/hung
    let wants = $"evaluating link timed out after ($EVAL_BOUND)"
    assert (not $r.ok and $r.error == $wants) $"eval timeout: ok ($r.ok) error ($r.error | to nuon), wants ($wants | to nuon)"
}

# meta.native_only: on WSL its verbs are not evaluated and declare nothing, other verbs and form factors evaluate.
def native-only-cases [work: path]: nothing -> nothing {
    let dir = $work | path join native-only
    mkdir $dir
    "use module.nu *\nexport def link [cfg: record] { file-text /x \"x\" }\nexport def system [cfg: record] { file-text /y \"y\" }\n"
        | save --force ($dir | path join mod.nu)
    let mods = [{id: n/native, dir: $dir, meta: {native_only: [system]}} {id: n/plain, dir: $dir, meta: {}}]
    let cfgs = {n/native: {}, n/plain: {}}
    let targets = {|ff verb|
        with-env {FORM_FACTOR: $ff, XDG_STATE_HOME: ($work | path join state)} { modules-eval $mods $verb $cfgs [] }
        | each {|r| assert $r.ok $"native-only ($ff) ($verb): ($r.id) failed: ($r.error)"; {id: $r.id, targets: ($r.decls | get target)} }
    }
    let cases = [
        [ff verb wants];
        [wsl system [[id targets]; [n/native []] [n/plain [/y]]]]
        [wsl link [[id targets]; [n/native [/x]] [n/plain [/x]]]]
        [desktop system [[id targets]; [n/native [/y]] [n/plain [/y]]]]
    ]
    for c in $cases {
        let got = do $targets $c.ff $c.verb
        assert equal $got $c.wants $"native-only ($c.ff) ($c.verb): got ($got | to nuon), wants ($c.wants | to nuon)"
    }
}

# State a deleted module left with outputs is planned for removal; a module still there, one with no outputs and one
# whose whole group dir is absent (the secrets submodule not checked out) are not.
def gone-cases [work: path]: nothing -> nothing {
    let repo = $work | path join gone-repo
    mkdir ($repo | path join configs kept)
    let state = $work | path join gone-state
    let modules = $state | path join dotfiles modules
    let states = [
        [id outputs];
        [kept/gone [{kind: file, target: /gone}]]
        [kept/here [{kind: file, target: /here}]]
        [kept/empty []]
        [absent/module [{kind: file, target: /absent}]]
    ]
    for s in $states {
        mkdir ($modules | path join $s.id)
        {input: "", run: "", time: "", outputs: $s.outputs} | save ($modules | path join $s.id link.nuon)
    }
    let got = with-env {XDG_STATE_HOME: $state, DOT_LAYER: user} { modules-gone {repo: $repo, modules: [{id: kept/here}]} link }
    assert equal $got [kept/gone] $"gone: got ($got | to nuon)"
}

# The secrets stamp moves with every edit to keys/: a changed, a deleted and a new key, in a secrets checkout with its own
# git and in one without, where the enclosing repo's git sees only the submodule's gitlink.
def secrets-stamp-cases [work: path]: nothing -> nothing {
    for own_git in [true false] {
        let repo = $work | path join $"stamp-repo-($own_git)"
        let keys = $repo | path join configs secrets keys
        mkdir $keys
        ^git -C $repo init --quiet
        "a" | save ($keys | path join a)
        "b" | save ($keys | path join b)
        let secrets = $repo | path join configs secrets
        if $own_git {
            ^git -C $secrets init --quiet
            ^git -C $secrets add --all
            ^git -C $secrets -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null commit --quiet --message init
        } else {
            ^git -C $repo update-index --add --cacheinfo $"160000,($SUBMODULE_COMMIT),configs/secrets"
        }
        let stamp = {|| with-env {DOTFILES_SECRETS: ""} { secrets-stamp $repo } }
        let clean = do $stamp
        assert equal (do $stamp) $clean $"stamp own git ($own_git): unchanged keys, same stamp"
        "a2" | save --force ($keys | path join a)
        let edited = do $stamp
        assert ($edited != $clean) $"stamp own git ($own_git): an edited key moves it"
        rm ($keys | path join b)
        let deleted = do $stamp
        assert ($deleted != $edited) $"stamp own git ($own_git): a deleted key moves it"
        "c" | save ($keys | path join c)
        assert ((do $stamp) != $deleted) $"stamp own git ($own_git): a new key moves it"
    }
    assert equal (with-env {DOTFILES_SECRETS: ""} { secrets-stamp ($work | path join stamp-none) }) "" "stamp: no keys/, empty stamp"
}

# The lib's stamp keeps the files a module's evaluation loads (module.nu and its imports, a lib file the mod.nu names)
# and drops the rest, so an edit to bench.nu re-evaluates nothing while one to module.nu or state.nu re-evaluates all.
def lib-stamp-cases [work: path]: nothing -> nothing {
    let dir = $work | path join lib-stamp-module
    mkdir $dir
    "use module.nu *\nuse ini.nu\nexport def link [cfg: record] { [] }\n" | save --force ($dir | path join mod.nu)
    let stamp = [module.nu state.nu ini.nu cause.nu bench.nu interruptible.sh pipeline.nu] | each { $"($in) 1 2" } | str join "\n"
    let kept = lib-stamp $stamp [$dir] | lines | each { split row " " | first }
    for f in [module.nu state.nu ini.nu cause.nu] { assert ($f in $kept) $"lib stamp: ($f) dropped, kept ($kept | to nuon)" }
    for f in [bench.nu interruptible.sh pipeline.nu] { assert ($f not-in $kept) $"lib stamp: ($f) kept, kept ($kept | to nuon)" }
    let bare = lib-stamp $stamp [] | lines | each { split row " " | first }
    assert ("ini.nu" not-in $bare) $"lib stamp: ini.nu kept with no module importing it, kept ($bare | to nuon)"
}

# A barrier runs once when its record is missing, when a watched path changed, with force, again after it failed, and
# never for a disabled owner or with nothing changed.
def barrier-cases [work: path]: nothing -> nothing {
    let dir = $work | path join barrier-module
    mkdir $dir
    let count = $work | path join barrier-count
    let watched = $work | path join barrier-watched
    let fail = $work | path join barrier-fail
    "one" | save --force $watched
    $"export def rebuild [] { if \(($fail | to nuon) | path exists\) { error make {msg: failing} }; \"x\\n\" | save --append ($count | to nuon) }\n"
    | save --force ($dir | path join mod.nu)
    let owner = {id: test/barrier, dir: $dir, broken: false, cfg: {enable: true}, meta: {barrier: {run: rebuild, watch: [$watched]}}}
    let ctx = {modules: [$owner], platform: {facts: {dot_test: true}}, layer: user}
    let runs = {|| if ($count | path exists) { open --raw $count | lines | length } else { 0 } }
    with-env {XDG_STATE_HOME: ($work | path join barrier-state), DOT_RUN_ID: "", DOT_RUN_FILE: "", FAILURES_FILE: ""} {
        barriers-run $ctx false | ignore
        assert equal (do $runs) 1 "a barrier with no record did not run"
        barriers-run $ctx false | ignore
        assert equal (do $runs) 1 "a barrier ran with nothing changed"
        "two" | save --force $watched
        barriers-run $ctx false | ignore
        assert equal (do $runs) 2 "a changed watched path did not run the barrier"
        barriers-run $ctx true | ignore
        assert equal (do $runs) 3 "a forced barrier did not run"
        touch $fail
        let failed = barriers-run $ctx true | first
        assert (not $failed.ok) "a failing barrier reported ok"
        rm $fail
        barriers-run $ctx false | ignore
        assert equal (do $runs) 4 "a barrier that failed last time did not run again"
        let off = $ctx | update modules [($owner | update cfg.enable false)]
        barriers-run $off true | ignore
        assert equal (do $runs) 4 "a disabled owner's barrier ran"
    }
}

# A user's system plan: root's record hashes root's paths and secrets, so only an input this user saw while root held
# the same converged record skips the evaluation; a root run since (another checkout, apply --system) ends the skip.
def converged-cases []: nothing -> nothing {
    let cases = [
        [name input recorded converged wants];
        ["the layer's own record" a a null true]
        ["changed since the layer's record" b a null false]
        ["seen with this record" b a {input: b, root: a} true]
        ["seen, but changed since" c a {input: b, root: a} false]
        ["seen, but root recorded it again since" b r {input: b, root: a} false]
        ["seen, but root recorded it not converged" b "" {input: b, root: ""} false]
        ["an older file's bare input" b a b false]
        ["never recorded, never seen" b "" null false]
    ]
    for c in $cases {
        let got = input-converged $c.input $c.recorded $c.converged
        assert equal $got $c.wants $"converged ($c.name): got ($got)"
    }
}

# The progress line: on stderr at the default level as log-info prints, through log-debug at DEBUG, none above INFO,
# and never an INFO record in the run file (the journal and dot log stay free of it).
def progress-cases [work: path]: nothing -> nothing {
    let run_file = $work | path join progress.jsonl
    let cases = [
        [name level wants];
        ["default" null "dot: system layer: reading modules"]
        ["info" INFO "dot: system layer: reading modules"]
        ["unknown level ranks as info" loud "dot: system layer: reading modules"]
        ["debug" DEBUG "dot: debug: system layer: reading modules"]
        ["warn" WARN ""]
    ]
    for c in $cases {
        rm --force $run_file
        let env_vars = {LOG_TAG: dot, DOT_RUN_FILE: $run_file, DOT_RUN_ID: test, DOT_LOG: $c.level}
        let run = with-env $env_vars { ^$nu.current-exe --no-config-file -I $env.FILE_PWD -c "use pipeline.nu [pipeline-progress]; pipeline-progress 'system layer: reading modules'" | complete }
        assert equal $run.exit_code 0 $"progress ($c.name): ($run.stderr)"
        assert equal ($run.stderr | str trim) $c.wants $"progress ($c.name): stderr"
        assert equal $run.stdout "" $"progress ($c.name): stdout"
        let levels = open --raw $run_file | lines | each { from json | get level }
        assert equal $levels [DEBUG] $"progress ($c.name): recorded"
    }
}

def main [] {
    let work = mktemp --directory --tmpdir dot-pipeline-test-XXXXXX
    # the user's git config (commit.gpgsign, a template dir) stays out of the scratch repos
    $env.GIT_CONFIG_GLOBAL = "/dev/null"
    $env.GIT_CONFIG_SYSTEM = "/dev/null"
    gate-cases
    held-cases
    pending-lines-cases
    pending-network-cases
    absent-cases $work
    alive-cases $work
    apply-cases
    step-timeout-cases $work
    lock-cases $work
    network-cases $work
    remote-pending-cases
    requires-cases $work
    remote-cases $work
    eval-timeout-cases $work
    native-only-cases $work
    gone-cases $work
    secrets-stamp-cases $work
    lib-stamp-cases $work
    barrier-cases $work
    converged-cases
    progress-cases $work
    rm --recursive --force $work
}
