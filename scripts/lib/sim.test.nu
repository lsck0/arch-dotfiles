#!/usr/bin/env -S nu --no-config-file
# dot as the user runs it, offline in a scratch checkout with a fixture tree, one per scenario, all at once.

use std/assert
use online.nu [OFFLINE_PENDING]
use checks.nu [check checks-exit]

const REPO = path self ../..
# the engine's files a checkout needs beside configs/: every .nu a lib file imports, and what doctor reads
const ENGINE_DIRS = [scripts profiles themes]
const ENGINE_FILES = [platforms/homelab.nu configs/base/apparmor/config/profiles.conf]
const NOW = "2026-01-02T03:04:05+00:00"
const NOW_RUN = "20260102T030405"
const NOW_DAY = "2026-01-02"
const ABSENT_PACKAGE = "dot-sim-absent-package"
const ABSENT_TOOL = "dot-sim-absent-tool"
const STEP_BOUND = 1sec
# cause.nu's hint for the timeout class, on the FAILURES line
const TIMEOUT_HINT = "fix: hung past its bound"
const EVAL_BOUND = 2sec
# a hung step: its bound and TERM's grace; a hung evaluation: the batch, then itself alone
const BOUNDS_WAIT_MAX = 14sec
# the work beside those waits, in ordinary applies timed just before it: a loaded machine slows both
const BOUNDS_WORK_MAX = 5
# how long a lock holder holds: long enough that a second holder started beside it would overlap
const HOLD = 500ms
const WAIT_MAX = 30sec
# a dot run past this is a hung engine: killed, so a broken bound fails the test instead of hanging it
const RUN_MAX = 180sec
const RUN_GRACE = 5sec
const POLL = 50ms
# about 20 s alone, near 47 s under dot test lint, which runs every test beside it
const TEST_TIME_MAX = 60sec
const EXIT_OK = 0
const EXIT_FAILED = 1
const EXIT_PENDING = 3
# timeout's own code at the bound, and the one after its KILL
const EXIT_KILLED = [124 137]
const COMMIT_SHA = '^[0-9a-f]{40}$'
const LOCK_BUSY = "another dot run holds the user layer, waiting for it"
# bash: argv in a session of its own (its pid the session's), stdout, stderr and exit code into $1, $2 and $0
const SPAWN = r#'setsid sh -c '"$@"; echo $? > "$0"' "$0" "${@:3}" > "$1" 2> "$2" < /dev/null & echo $!'#
const GIT = [-c user.name=sim -c user.email=sim@sim -c commit.gpgsign=false -c core.hooksPath=/dev/null]

# The engine as a checkout of its own: no module but the fixtures, git so status names a generation.
def template-build [root: path]: nothing -> path {
    let repo = $root | path join template
    mkdir ($repo | path join platforms) ($repo | path join configs)

    for d in $ENGINE_DIRS {
        # scripts/mod.nu is a root module: it would link the real commands into the scratch HOME
        ^rsync -a --exclude=/mod.nu --exclude=*.test.nu --exclude=*.test.sh $"($REPO)/($d)/" $"($repo)/($d)/"
    }

    for f in $ENGINE_FILES {
        mkdir ($repo | path join $f | path dirname)
        ^cp ($REPO | path join $f) ($repo | path join $f)
    }

    # the scripts lib files import from module dirs, without their mod.nu, which would make them modules
    (^rsync -a --prune-empty-dirs --exclude=/secrets/ --exclude=mod.nu --exclude=*.test.nu --include=*/ --include=*.nu
        --exclude=* $"($REPO)/configs/" $"($repo)/configs/")

    assert not ($repo | path join scripts mod.nu | path exists) "template: scripts/mod.nu would link the real commands into the scratch HOME"
    assert not ($repo | path join configs secrets | path exists) "template: the private submodule was copied"
    assert (glob ($repo | path join configs ** mod.nu) | is-empty) "template: a module beside the fixtures"
    assert ($repo | path join scripts lib pipeline-cli.nu | path exists) "template: no pipeline-cli.nu, every dot would fail to start"

    ^git -C $repo init --quiet
    ^git -C $repo add --all
    ^git -C $repo ...$GIT commit --quiet --message sim
    assert (($repo | path join .git | path exists) and (^git -C $repo status --porcelain | is-empty)) "template: its commit left files out"

    $repo
}

# A scenario's checkout, HOME and scratch; groups are the platform's.
def sandbox-create [root: path, template: path, name: string, groups: list<string>]: nothing -> record {
    let base = $root | path join $name
    let repo = $base | path join repo
    assert not ($base | path exists) $"sandbox ($name): two scenarios share it"
    assert ($template | path join .git | path exists) $"sandbox ($name): the template is no checkout"
    assert ($groups | all { $in =~ '^[a-z]+$' }) $"sandbox ($name): no group's name among ($groups | to nuon)"

    mkdir $base
    ^cp -a $template $repo
    # no groups: every group under configs/
    {hostname: sim, form_factor: desktop} | if ($groups | is-empty) { $in } else { insert groups $groups }
        | $"($in | to nuon)\n" | save ($repo | path join platforms local.nuon)
    let home = $base | path join home
    let dirs = {
        HOME: $home, XDG_CONFIG_HOME: ($home | path join .config), XDG_STATE_HOME: ($home | path join .local state)
        XDG_CACHE_HOME: ($home | path join .cache), XDG_DATA_HOME: ($home | path join .local share)
        XDG_RUNTIME_DIR: ($base | path join runtime), TMPDIR: ($base | path join tmp), DOT_SIM_DIR: ($base | path join sim)
    }

    assert ($home != $nu.home-dir) $"sandbox ($name): it would apply into the real home"

    $dirs | values | each { mkdir $in }
    mkdir ($home | path join .local bin) ($home | path join out)
    ^chmod 700 $dirs.XDG_RUNTIME_DIR
    let reachable = $base | path join reachable
    touch $reachable

    {
        repo: $repo, home: $home, out: ($home | path join out), sim: $dirs.DOT_SIM_DIR, state: ($dirs.XDG_STATE_HOME | path join dotfiles)
        env: ($dirs | merge {
            PATH: ($env.PATH | str join ":"), LANG: C.UTF-8, DOT_SYSTEM: skip, DOT_NO_JOURNAL: 1, DOTFILES_UNATTENDED: 1, DOT_NOW: $NOW
            GIT_CONFIG_GLOBAL: /dev/null, GIT_CONFIG_SYSTEM: /dev/null, DOT_NETWORK_PROBE_URL: $"file://($reachable)"
        })
    }
}

def module-write [sb: record, id: string, body: string]: nothing -> nothing {
    assert ($id =~ '^[a-z]+/[a-z-]+$') $"module-write: ($id) is no <group>/<module>"
    assert ($body | str contains "export def ") $"module-write ($id): no verb, the module does nothing"
    let dir = $sb.repo | path join configs $id
    mkdir $dir
    $"use module.nu *\n($body)\n" | save --force ($dir | path join mod.nu)
}

def dot-argv [sb: record, words: list<string>, vars: record]: nothing -> list<string> {
    let merged = $sb.env | merge $vars
    assert equal $merged.DOT_SYSTEM skip "dot-argv: a scenario would ask for root"
    assert ($RUN_MAX > $BOUNDS_WAIT_MAX and $RUN_MAX > $WAIT_MAX) $"dot-argv: ($RUN_MAX) kills a run the scenarios still wait for"
    assert ($merged.HOME | str starts-with ($sb.repo | path dirname)) $"dot-argv: HOME is outside the scenario: ($merged.HOME)"
    let env_vars = $merged | items {|k, v| $"($k)=($v)" }

    [
        timeout --kill-after $"($RUN_GRACE / 1sec)" $"($RUN_MAX / 1sec)" env -i ...$env_vars unshare --user --map-current-user --net
        $nu.current-exe --no-config-file ($sb.repo | path join scripts lib pipeline-cli.nu) ...$words
    ]
}

# dot <words> in the checkout, offline, the scenario's env with vars over it.
def dot [sb: record, words: list<string>, vars: record = {}]: nothing -> record {
    assert ($words | is-not-empty) "dot: no command, only its usage"
    let argv = dot-argv $sb $words $vars
    let run = do { cd $sb.repo; ^$argv.0 ...($argv | skip 1) | complete }
    assert ($run.exit_code not-in $EXIT_KILLED) $"dot ($words | str join ' '): hung, killed after ($RUN_MAX):\n($run.stderr)"
    $run
}

# system-due-now's reasons in the checkout: dot sync's question before it enters root, asked as the user.
def due-reasons [sb: record]: nothing -> list<string> {
    let argv = dot-argv $sb [] {}
    let entry = $argv | enumerate | where { $in.item | str ends-with pipeline-cli.nu } | get index.0
    let call = [-I ($sb.repo | path join scripts lib) -c $"source ($sb.repo | path join scripts lib run.nu); system-due-now | get due | to json"]
    let run = do { cd $sb.repo; ^$argv.0 ...($argv | slice 1..<$entry) ...$call | complete }
    assert equal $run.exit_code $EXIT_OK $"due-reasons: the question itself failed:\n($run.stderr)"
    let due = $run.stdout | from json
    assert ($due | describe | str starts-with "list") $"due-reasons: no list of reasons: ($run.stdout)"
    $due
}

# dot <words> in a session of its own, its output and exit code into files named name: {pid, out, err, code}.
def dot-spawn [sb: record, name: string, words: list<string>]: nothing -> record {
    let files = {
        out: ($sb.sim | path join $"($name).out"), err: ($sb.sim | path join $"($name).err"), code: ($sb.sim | path join $"($name).code")
    }

    assert not ($files.code | path exists) $"dot-spawn: ($name) ran before, its old exit code would count"
    let argv = dot-argv $sb $words {}
    let pid = do { cd $sb.repo; ^bash -c $SPAWN $files.code $files.out $files.err ...$argv } | str trim
    assert ($pid =~ '^[1-9][0-9]*$') $"dot-spawn ($name): no pid: ($pid | to nuon)"
    $files | insert pid $pid
}

def wait-for [cond: closure]: nothing -> bool {
    assert ($POLL < $WAIT_MAX) $"wait-for: asks once, then sleeps ($POLL) past its ($WAIT_MAX)"
    let deadline = (date now) + $WAIT_MAX
    mut met = do $cond

    while not $met and (date now) < $deadline {
        sleep $POLL
        $met = do $cond
    }

    $met
}

def spawned-code [run: record]: nothing -> any {
    if not (wait-for { $run.code | path exists }) { return null }
    wait-for { (open --raw $run.code | str trim) != "" } | ignore
    let code = open --raw $run.code | str trim
    assert ($code =~ '^[0-9]+$') $"spawned-code: the run left ($code | to nuon) as its exit code:\n(open --raw $run.err)"
    $code | into int
}

def text-of [file: path]: nothing -> any {
    assert ($file | str starts-with "/") $"text-of: ($file) depends on the working directory"
    if ($file | path exists) { open --raw $file }
}

def failures-of [sb: record]: nothing -> list<string> {
    assert ($sb.repo | path join scripts lib | path exists) $"failures-of: ($sb.repo) is no checkout, a run there never failed"
    let file = $sb.repo | path join FAILURES.config
    if ($file | path exists) { open --raw $file | lines | where $it != "" } else { [] }
}

def pending-of [sb: record]: nothing -> list<string> {
    let file = $sb.state | path join modules-pending
    let lines = if ($file | path exists) { open --raw $file | lines | where $it != "" | sort } else { [] }
    assert ($lines | all { $in =~ '^[a-z]+/[a-z-]+: .' }) $"pending-of: a line without its module or reason: ($lines | to nuon)"
    $lines
}

def record-of [sb: record, id: string]: nothing -> any {
    assert ($sb.repo | path join configs $id mod.nu | path exists) $"record-of: ($id) is no module of the scenario, it never had a record"
    try { open ($sb.state | path join modules $id link.nuon) } catch { null }
}

def status-json [sb: record]: nothing -> record {
    let run = dot $sb [status --json]
    let status = try { $run.stdout | from json } catch { null }
    assert ($status != null) $"status-json: dot status --json printed no json:\n($run.stderr)"
    assert ($status.checks? | is-not-empty) $"status-json: a status without its checks: ($status | columns | str join ' ')"
    $status
}

def status-check [status: record, check: string]: nothing -> any {
    let rows = $status.checks | where check == $check
    assert ($rows | is-not-empty) $"status-check: dot status has no check ($check): ($status.checks.check | uniq | str join ' ')"
    $rows.0.level
}

def preserved-of [sb: record, target: path]: nothing -> list<string> {
    assert ($target | str starts-with "/") $"preserved-of: the copies mirror absolute paths: ($target)"
    glob $"($sb.state)/preserved($target).*" | sort | each { open --raw $in }
}

const BASE_FULL = 'export def link [cfg: record] {
    let out = $env.HOME | path join out
    [
        (file-text ($out | path join base.txt) "base\n") (file-text ($out | path join taken taken.txt) "managed\n")
        (file-text ($out | path join lone nested file.txt) "lone\n")
    ]
}'
const BASE_RETIRED = 'export def link [cfg: record] { [(file-text ($env.HOME | path join out base.txt) "base\n")] }'
const EXTRA = 'export def link [cfg: record] { [(file-text ($env.HOME | path join out extra.txt) "extra\n")] }'
const DEP = 'export const meta = {deps: [sim/base]}
export def link [cfg: record] { [(file-text ($env.HOME | path join out dep.txt) "dep\n")] }'

def due [sb: record]: nothing -> list<record> {
    module-write $sb sim/base $BASE_FULL
    let reasons = due-reasons $sb
    assert ($reasons | is-not-empty) "due: a machine root never entered has nothing due, the reasons say nothing"
    [(check "due: the system layer's state reads as the user" [] ($reasons | where $it =~ "could not be read"))]
}

def converge [sb: record]: nothing -> list<record> {
    module-write $sb sim/base $BASE_FULL
    module-write $sb sim/dep $DEP
    module-write $sb extra/kept $EXTRA
    let taken = $sb.out | path join taken taken.txt
    let base = $sb.out | path join base.txt

    mkdir ($taken | path dirname)
    "original\n" | save $taken
    let first = dot $sb [apply]
    assert equal $first.exit_code $EXIT_OK $"converge: the first apply failed, nothing after it means anything:\n($first.stderr)"
    assert ($sb.out | path join lone nested | path exists) "converge: no emptied dir to prune later"
    let wrote = [base.txt taken/taken.txt lone/nested/file.txt dep.txt extra.txt] | each {|f| text-of ($sb.out | path join $f) }
    let recorded = record-of $sb sim/base
    let ledger = text-of ($sb.state | path join ledger) | default "" | lines
    let taken_aside = preserved-of $sb $taken
    let again = dot $sb [plan]

    "hand\n" | save --force $base
    assert ((text-of $base) != "base\n") "converge: the hand edit changed nothing, so it tests no drift"
    let drift_plan = dot $sb [plan]
    let drift_apply = dot $sb [apply]
    let drift_kept = text-of $base
    let drift_status = status-json $sb
    let forced = dot $sb [apply --force]
    let forced_text = text-of $base

    "{input: \"abc" | save --force ($sb.state | path join modules sim dep link.nuon)
    assert (record-of $sb sim/dep | is-empty) "converge: the cut record still reads, so it tests no truncation"
    let truncated_plan = dot $sb [plan]
    let truncated_apply = dot $sb [apply]
    let rerecorded = record-of $sb sim/dep | get --optional outputs.target

    module-write $sb sim/base $BASE_RETIRED
    let retired = dot $sb [apply]
    assert ([dep.txt extra.txt] | all {|f| $sb.out | path join $f | path exists }) "converge: the deleted modules left no file to remove or keep"
    rm --recursive ($sb.repo | path join configs sim dep) ($sb.repo | path join configs extra)
    let gone = dot $sb [apply]
    let status = status-json $sb

    [
        (check "converge: first apply" {exit: $EXIT_OK, stderr_crash: false} {
            exit: $first.exit_code, stderr_crash: ($first.stderr | str contains panic)
        })
        (check "converge: every file written" ["base\n" "managed\n" "lone\n" "dep\n" "extra\n"] $wrote)
        (check "converge: a file dot never wrote is preserved aside" ["original\n"] $taken_aside)
        (check "converge: a login's first apply ends its fresh state for migrations" true ("initialised user" in $ledger))
        (check "converge: the record's time is the clock's" $NOW ($recorded.time? | default "" | into datetime | format date "%+"))
        (check "converge: a second plan has nothing to apply" "nothing to apply" ($again.stdout | str trim))
        (check "drift: plan names it" true ($drift_plan.stdout =~ $'drift\s+($base)'))
        (check "drift: apply keeps a hand edit" {exit: $EXIT_OK, text: "hand\n"} {exit: $drift_apply.exit_code, text: $drift_kept})
        (check "drift: status lists it changed since its apply" [[module target]; [sim/base $base]] (
            $drift_status.drift? | default [] | select --optional module target
        ))
        (check "drift: apply --force puts it back, the edit preserved" {exit: $EXIT_OK, text: "base\n", aside: ["hand\n"]} {
            exit: $forced.exit_code, text: $forced_text, aside: (preserved-of $sb $base)
        })
        (check "truncated record: plan and apply go through" [$EXIT_OK $EXIT_OK] [$truncated_plan.exit_code $truncated_apply.exit_code])
        (check "truncated record: recorded again" [($sb.out | path join dep.txt)] $rerecorded)
        (check "retired: the original comes back into its emptied dir" {exit: $EXIT_OK, text: "original\n"} {
            exit: $retired.exit_code, text: (text-of $taken)
        })
        (check "retired: an emptied dir is pruned" false ($sb.out | path join lone | path exists))
        (check "deleted module: its file removed" {exit: $EXIT_OK, there: false} {
            exit: $gone.exit_code, there: ($sb.out | path join dep.txt | path exists)
        })
        (check "deleted group: a whole group dir gone undoes nothing, as an unpulled submodule" "extra\n" (text-of ($sb.out | path join extra.txt)))
        (check "status: the last run is the clock's" true ($status.last_run? | default "" | str starts-with $NOW_RUN))
        (check "status: preserved, oldest the clock's day" true ($status.preserved? | default "" | str contains $"oldest ($NOW_DAY)"))
        (check "status: no FAILURES and no crash" [ok ok] [(status-check $status failures) (status-check $status crash)])
    ]
}

def scheduler [sb: record]: nothing -> list<record> {
    let file = {|name| $"export def link [cfg: record] { [\(file-text \($env.HOME | path join out ($name).txt\) \"($name)\\n\"\)] }" }
    module-write $sb sim/fine (do $file fine)
    module-write $sb sim/uses-fine $"export const meta = {deps: [sim/fine]}\n(do $file uses-fine)"
    module-write $sb sim/broken-nopkg ($"export const meta = {packages: {pacman: [($ABSENT_PACKAGE)]}}\n"
        + "export def link [cfg: record] { error make {msg: \"sim broke too\"} }")
    module-write $sb sim/nopkg $"export const meta = {packages: {pacman: [($ABSENT_PACKAGE)]}}\n(do $file nopkg)"
    module-write $sb sim/uses-nopkg $"export const meta = {deps: [sim/nopkg]}\n(do $file uses-nopkg)"
    module-write $sb sim/chain $"export const meta = {deps: [sim/uses-nopkg]}\n(do $file chain)"
    module-write $sb sim/broken 'export def link [cfg: record] { error make {msg: "sim broke at eval"} }'
    module-write $sb sim/uses-broken $"export const meta = {deps: [sim/broken]}\n(do $file uses-broken)"
    module-write $sb sim/fail $"export def link [cfg: record] { [\(exec tool [($ABSENT_TOOL)]\)] }"
    module-write $sb sim/uses-fail $"export const meta = {deps: [sim/fail]}\n(do $file uses-fail)"
    module-write $sb late/ordered (do $file ordered)
    "sim\n" | save ($sb.repo | path join configs late dependencies.txt)
    assert (which $ABSENT_TOOL | is-empty) $"scheduler: ($ABSENT_TOOL) is installed, the missing tool is none"
    assert (glob ($sb.out | path join "*.txt") | is-empty) "scheduler: a file is there before any module wrote it"
    let run = dot $sb [apply]
    let failures = failures-of $sb
    let pending = pending-of $sb
    let written = [fine uses-fine nopkg uses-nopkg chain uses-broken uses-fail ordered]
        | each {|n| {$n: ($sb.out | path join $"($n).txt" | path exists)} } | into record

    assert ($failures | any { str starts-with "sim/fail " }) $"partial: no FAILURES line to clear: ($failures | to nuon)"
    assert ($pending | any { str starts-with "sim/uses-fail:" }) $"partial: no hold to lift: ($pending | to nuon)"
    module-write $sb sim/fail 'export def link [cfg: record] { [(exec tool ["true"])] }'
    let fixed = dot $sb [apply sim/fail]

    [
        (check "scheduler: a failure wins over pending" $EXIT_FAILED $run.exit_code)
        (check "scheduler: one FAILURES line per failed module" [sim/broken sim/broken-nopkg sim/fail] (
            $failures | each { split row " " | first } | sort
        ))
        (check "scheduler: the eval error is its line" true ($failures | any { str starts-with "sim/broken link/eval: " }))
        (check "scheduler: the missing tool is named" true ($failures | any {|l|
            ($l | str starts-with "sim/fail link/exec tool: ") and ($l | str contains $"($ABSENT_TOOL) not installed")
        }))
        (check "scheduler: pending lines" [
            $"sim/broken-nopkg: packages missing: ($ABSENT_PACKAGE); dot apply --packages"
            $"sim/chain: waits on sim/uses-nopkg \(pending\)"
            $"sim/nopkg: packages missing: ($ABSENT_PACKAGE); dot apply --packages"
            "sim/uses-broken: waits on sim/broken (failed)"
            "sim/uses-fail: waits on sim/fail (failed)"
            "sim/uses-nopkg: waits on sim/nopkg (pending)"
        ] $pending)
        (check "scheduler: only the free modules wrote" {
            fine: true, uses-fine: true, nopkg: false, uses-nopkg: false, chain: false, uses-broken: false, uses-fail: false, ordered: true
        } $written)
        (check "partial: the fixed module goes through" true ($fixed.exit_code != $EXIT_FAILED))
        (check "partial: its FAILURES line goes, the others stay" [sim/broken sim/broken-nopkg] (
            failures-of $sb | each { split row " " | first } | sort
        ))
        (check "partial: holds on it go, the rest stay" false (pending-of $sb | any { str starts-with "sim/uses-fail:" }))
        (check "partial: other pending lines kept" true (pending-of $sb | any { str starts-with "sim/nopkg:" }))
    ]
}

const STEPS = 'export def mark [file: string] { touch $file }
export def refuse [code: string] {
    let cause = "git fetch of https://example.invalid failed: fatal: unable to access"
    error make {msg: $"($cause): The requested URL returned error: ($code)"}
}'

def network [sb: record]: nothing -> list<record> {
    let out = $sb.out
    let step_module = {|id, decl, deps|
        module-write $sb $id $"($STEPS)\nexport const meta = {deps: ($deps | to nuon)}\nexport def link [cfg: record] { [\(($decl)\)] }"
    }

    do $step_module sim/fetch $"step mark ($out | path join fetched | to nuon) --network" []
    do $step_module sim/uses-fetch $"step mark ($out | path join used | to nuon)" [sim/fetch]
    do $step_module sim/outage "step refuse '503' --network" []
    do $step_module sim/gone "step refuse '404' --network" []
    do $step_module sim/local "step refuse '503'" []
    let source = $out | path join source
    do $step_module sim/requires $"step mark ($out | path join built | to nuon) --requires ($source | to nuon)" []
    assert not ($source | path exists) "network: the required source is there from the start"
    assert not ($sb.sim | path join unreachable | path exists) "network: the probe that must fail finds its file"
    assert ($sb.env.DOT_NETWORK_PROBE_URL | str replace "file://" "" | path exists) "network: the probe that must answer finds no file"
    assert ($OFFLINE_PENDING != "") "network: any pending line would read as offline"
    let offline = dot $sb [apply] {DOT_NETWORK_PROBE_URL: $"file://($sb.sim)/unreachable"}
    let offline_pending = pending-of $sb
    let offline_failures = failures-of $sb | each { split row " " | first }
    let offline_ran = [fetched used] | each {|f| $out | path join $f | path exists }
    let online = dot $sb [apply]
    let online_pending = pending-of $sb
    let online_failures = failures-of $sb | each { split row " " | first } | sort
    let online_ran = [fetched used built] | each {|f| $out | path join $f | path exists }

    assert not ($out | path join built | path exists) "requires: it ran before its source was there"
    touch $source
    let present = dot $sb [apply]

    [
        (check "offline: network steps wait, a local failure fails" $EXIT_FAILED $offline.exit_code)
        (check "offline: pending lines" [
            $"sim/fetch: ($OFFLINE_PENDING)"
            $"sim/gone: ($OFFLINE_PENDING)"
            $"sim/outage: ($OFFLINE_PENDING)"
            $"sim/requires: waits on ~/out/source, not there yet"
            "sim/uses-fetch: waits on sim/fetch (pending)"
        ] $offline_pending)
        (check "offline: only the step without --network failed" [sim/local] $offline_failures)
        (check "offline: nothing downloaded, the dependent waited" [false false] $offline_ran)
        (check "online: a 404 and a local 503 fail" [sim/gone sim/local] $online_failures)
        (check "online: a remote's 503 waits" [
            "sim/outage: the remote answered 503, retried on the next apply" "sim/requires: waits on ~/out/source, not there yet"
        ] $online_pending)
        (check "online: the download and its dependent ran, --requires still waits" [true true false] $online_ran)
        (check "requires: runs once its source is there" true ($out | path join built | path exists))
        (check "requires: no longer pending" false (pending-of $sb | any { str starts-with "sim/requires:" }))
        (check "online: nothing passed for pending stays" true ($present.exit_code == $EXIT_FAILED))
    ]
}

# A tarball of one dir tree holding tree/file.txt with text, beside the scenario: {url, sha256}.
def archive-make [sb: record, name: string, text: string]: nothing -> record {
    let src = $sb.sim | path join $name
    mkdir ($src | path join tree)
    $text | save --force ($src | path join tree file.txt)
    let tarball = $sb.sim | path join $"($name).tar.gz"
    ^tar -czf $tarball -C $src tree
    let members = ^tar -tzf $tarball | lines
    assert ("tree/file.txt" in $members) $"archive-make ($name): packed ($members | to nuon)"
    let archive = {url: $"file://($tarball)", sha256: (open --raw $tarball | hash sha256)}
    assert ($archive.sha256 =~ '^[0-9a-f]{64}$') $"archive-make ($name): no sha256: ($archive.sha256)"
    $archive
}

def fetch-module [sb: record, archive: record, member: string = "tree"]: nothing -> nothing {
    let dest = $sb.out | path join tree
    assert ($archive.url | str starts-with $"file://($sb.sim)/") $"fetch-module: ($archive.url) is out of an offline scenario's reach"
    let decl = $"fetch-file ($archive.url | to nuon) ($archive.sha256 | to nuon) ($dest | to nuon) --extract ($member | to nuon)"
    module-write $sb sim/fetched $"export def link [cfg: record] { [\(($decl)\)] }"
}

def fetch [sb: record]: nothing -> list<record> {
    let file = $sb.out | path join tree file.txt
    let one = archive-make $sb v1 "one\n"
    let two = archive-make $sb v2 "two\n"
    assert ($one.sha256 != $two.sha256) "fetch: both pins name one archive, so it tests no bump"
    fetch-module $sb $one
    let first = dot $sb [apply]
    let fetched = text-of $file
    let again = dot $sb [plan]

    rm --recursive ($sb.out | path join tree)
    assert ((text-of $file) == null) "fetch: the dest is still there, so it tests no restore"
    # what a run killed mid-extract leaves beside dest
    let stale = $sb.out | path join tree.dot-extract
    mkdir ($stale | path join tree)
    "stale\n" | save ($stale | path join tree stale.txt)
    let deleted_apply = dot $sb [apply]
    let restored = text-of $file
    let leftover = $sb.out | path join tree stale.txt | path exists

    fetch-module $sb $two
    let bumped = dot $sb [apply]
    let bumped_text = text-of $file

    fetch-module $sb (archive-make $sb v3 "three\n") no-such-member
    let missing = dot $sb [apply]
    let missing_text = text-of $file
    let missing_failures = failures-of $sb

    # half a download from a server that cannot resume: curl refuses with 33 as long as the half is there
    let four = archive-make $sb v4 "four\n"
    let half = $sb.env.XDG_CACHE_HOME | path join dotfiles fetch $"($four.sha256).part"
    assert ($half | path dirname | path exists) "fetch: the cache is elsewhere, so it tests no resume"
    "half" | save $half
    let stub = $sb.sim | path join bin
    mkdir $stub
    r#'#!/bin/sh
while [ $# -gt 1 ]; do [ "$1" = -o ] && part=$2; shift; done
case "$part" in *.part) ;; *) exit 0 ;; esac
[ -s "$part" ] && exit 33
cp "${1#file://}" "$part"
'# | save ($stub | path join curl)
    ^chmod +x ($stub | path join curl)
    fetch-module $sb $four
    let refused = dot $sb [apply] {PATH: $"($stub):($sb.env.PATH)"}

    [
        (check "fetch: first apply extracts the member" {exit: $EXIT_OK, text: "one\n"} {exit: $first.exit_code, text: $fetched})
        (check "fetch: a second plan has nothing to apply" "nothing to apply" ($again.stdout | str trim))
        (check "fetch: apply restores a deleted dest" {exit: $EXIT_OK, text: "one\n"} {exit: $deleted_apply.exit_code, text: $restored})
        (check "fetch: a killed run's extract dir is not merged into dest" false $leftover)
        (check "fetch: a new pin replaces the old dest" {exit: $EXIT_OK, text: "two\n"} {exit: $bumped.exit_code, text: $bumped_text})
        (check "fetch: a missing member fails its module, the old dest kept" {exit: $EXIT_FAILED, text: "two\n"} {
            exit: $missing.exit_code, text: $missing_text
        })
        (check "fetch: a download the server cannot resume starts over" {exit: $EXIT_OK, text: "four\n"} {
            exit: $refused.exit_code, text: (text-of $file)
        })
        (check "fetch: the failure names its module" true ($missing_failures | any { str starts-with "sim/fetched" }))
        (check "fetch: no extract dir left, failed or not" [] (glob $"($sb.out)/*.dot-*"))
    ]
}

# A repo of two commits, file.txt "one" then "two", beside the scenario: their hashes.
def repo-make [sb: record]: nothing -> list<string> {
    let src = $sb.sim | path join src
    ^git init --quiet $src
    # a pin that is not the tip is fetched by its hash
    ^git -C $src config uploadpack.allowAnySHA1InWant true

    let commits = ["one\n" "two\n"] | each {|text|
        $text | save --force ($src | path join file.txt)
        ^git -C $src add file.txt
        ^git -C $src ...$GIT commit --quiet --message $text
        ^git -C $src rev-parse HEAD | str trim
    }

    assert equal ($commits | uniq | length) 2 $"repo-make: the second commit moved nothing: ($commits | to nuon)"
    assert ($commits | all { $in =~ $COMMIT_SHA }) $"repo-make: git gave no hash: ($commits | to nuon)"
    $commits
}

def fetch-git-module [sb: record, commit: string]: nothing -> nothing {
    let url = $"file://($sb.sim | path join src)"
    assert ($commit =~ $COMMIT_SHA) $"fetch-git-module: ($commit) is no pin"
    assert ($sb.sim | path join src .git | path exists) $"fetch-git-module: no repo behind ($url)"
    let decl = $"fetch-git ($url | to nuon) ($commit | to nuon) ($sb.out | path join checkout | to nuon)"
    module-write $sb sim/cloned $"export def link [cfg: record] { [\(($decl)\)] }"
}

def fetch-git [sb: record]: nothing -> list<record> {
    let checkout = $sb.out | path join checkout
    let file = $checkout | path join file.txt
    let commits = repo-make $sb

    fetch-git-module $sb $commits.0
    let first = dot $sb [apply]
    let fetched = text-of $file
    let again = dot $sb [plan]

    rm --recursive $checkout
    assert ((text-of $file) == null) "fetch-git: the checkout is still there, so it tests no restore"
    let deleted_apply = dot $sb [apply]
    let restored = text-of $file

    # a commit made in the checkout moves it off its pin; an unchanged module is fresh and never looks, so its file
    # changes beside the pin, as any edit of a module does
    "moved\n" | save --force $file
    ^git -C $checkout ...$GIT commit --quiet --all --message moved
    assert ((^git -C $checkout rev-parse HEAD | str trim) not-in $commits) "fetch-git: the checkout is still at a pin, so it tests no return"
    "# edited\n" | save --append ($sb.repo | path join configs sim cloned mod.nu)
    let moved_apply = dot $sb [apply]
    let moved_back = text-of $file

    # what a git killed mid-fetch leaves; a file of the tool's own beside the checkout stays
    let locks = [shallow.lock index.lock] | each {|name| $checkout | path join .git $name }
    $locks | each {|lock| "" | save $lock } | ignore
    "mine\n" | save ($checkout | path join model.bin)
    fetch-git-module $sb $commits.1

    # a process named git working there: the locks are its own; asked outside dot's namespace, which hides its cwd
    let git = $sb.sim | path join git
    ^cp (which --all sleep | where type == external | get 0.path) $git
    let running = job spawn { cd $checkout; ^$git 300 }
    let git_there = wait-for { (^pgrep --full $"^($git) 300" | complete).exit_code == 0 }
    let call = [($"file://($sb.sim | path join src)") $commits.1 $checkout] | each { to nuon } | str join " "
    let busy = with-env $sb.env {
        ^$nu.current-exe --no-config-file -I ($sb.repo | path join scripts lib) -c $"use fetch.nu [fetch-git-run]; fetch-git-run ($call)" | complete
    }
    let kept = $locks | all { path exists }
    job kill $running
    let git_gone = wait-for { (^pgrep --full $"^($git) 300" | complete).exit_code != 0 }
    assert ($git_there and $git_gone) "fetch-git: the other git did not come and go, so it tests nothing"
    let bumped = dot $sb [apply]

    [
        (check "fetch-git: first apply checks out the pin" {exit: $EXIT_OK, text: "one\n"} {exit: $first.exit_code, text: $fetched})
        (check "fetch-git: a second plan has nothing to apply" "nothing to apply" ($again.stdout | str trim))
        (check "fetch-git: apply restores a deleted checkout" {exit: $EXIT_OK, text: "one\n"} {exit: $deleted_apply.exit_code, text: $restored})
        (check "fetch-git: an evaluated module returns a checkout moved off its pin" {exit: $EXIT_OK, text: "one\n"} {
            exit: $moved_apply.exit_code, text: $moved_back
        })
        (check "fetch-git: a running git keeps its locks" {exit: $EXIT_FAILED, locks: true} {exit: $busy.exit_code, locks: $kept})
        (check "fetch-git: a killed git's locks go, the tool's files stay" {locks: false, model: "mine\n"} {
            locks: ($locks | any { path exists }), model: (text-of ($checkout | path join model.bin))
        })
        (check "fetch-git: a new pin checks out its commit" {exit: $EXIT_OK, text: "two\n"} {exit: $bumped.exit_code, text: (text-of $file)})
    ]
}

# a dependency that makes what its dependent reads, as d2launcher's LoD base for pd2; VERSION is what it writes
const MAKER = 'export def link [cfg: record] {
    let base = $env.HOME | path join out base
    [(exec base [sh -c "echo VERSION > \"$0\"" $base] --creates $base --key "VERSION")]
}'
# each evaluation leaves a line in reader.evals
const READER = 'export const meta = {deps: [sim/maker]}
export def link [cfg: record] {
    "eval\n" | save --append ($env.DOT_SIM_DIR | path join reader.evals)
    let base = $env.HOME | path join out base
    if not ($base | path exists) { return [] }
    [(file-text ($env.HOME | path join out reader.txt) (open --raw $base))]
}'
const BYSTANDER = 'export const meta = {deps: [sim/maker]}
export def link [cfg: record] { [(file-text ($env.HOME | path join out bystander.txt) "by\n")] }'

def replan [sb: record]: nothing -> list<record> {
    let reader = $sb.out | path join reader.txt
    let evals = {|| text-of ($sb.sim | path join reader.evals) | default "" | lines | length }

    assert ($MAKER | str contains VERSION) "replan: both makers would write the same, so it tests no change"
    module-write $sb sim/maker ($MAKER | str replace --all VERSION v1)
    module-write $sb sim/reader $READER
    module-write $sb sim/bystander $BYSTANDER
    let first = dot $sb [apply]
    let read = text-of $reader
    let again = dot $sb [plan]
    let before_idle = do $evals
    assert ($before_idle > 0) "replan: the reader counts no evaluation, an idle apply would always show none"
    let idle = dot $sb [apply]
    let idle_evals = (do $evals) - $before_idle
    assert ((text-of $reader) == $read) "replan: the reader moved before its dependency did"

    # only the dependency changes: its dependent is fresh, so replanned or left stale
    module-write $sb sim/maker ($MAKER | str replace --all VERSION v2)
    let bumped = dot $sb [apply]

    [
        (check "replan: one apply converges a dependent on what its dependency made" {exit: $EXIT_OK, text: "v1\n"} {
            exit: $first.exit_code, text: $read
        })
        (check "replan: a second plan has nothing to apply" "nothing to apply" ($again.stdout | str trim))
        (check "replan: a dependent unaffected by it is still written" "by\n" (text-of ($sb.out | path join bystander.txt)))
        (check "replan: an apply that changes nothing evaluates no dependent" {exit: $EXIT_OK, evals: 0} {
            exit: $idle.exit_code, evals: $idle_evals
        })
        (check "replan: a dependency's change reaches its fresh dependent in one apply" {exit: $EXIT_OK, text: "v2\n"} {
            exit: $bumped.exit_code, text: (text-of $reader)
        })
    ]
}

const HANG = 'export def hang [pidfile: string] { ^sh -c $"setsid sleep 300 & echo $! > ($pidfile); sleep 300" }
export def link [cfg: record] { [(step hang ($env.DOT_SIM_DIR | path join grandchild.pid))] }'

def bounds [sb: record]: nothing -> list<record> {
    let pidfile = $sb.sim | path join grandchild.pid
    module-write $sb sim/ordinary 'export def link [cfg: record] { [(file-text ($env.HOME | path join out ordinary.txt) "ordinary\n")] }'
    let ordinary = timeit { dot $sb [apply] }
    assert (($sb.out | path join ordinary.txt | path exists)) "bounds: the ordinary apply wrote nothing, it times no work"
    module-write $sb sim/hung $HANG
    module-write $sb sim/after-hang "export const meta = {deps: [sim/hung]}\nexport def link [cfg: record] { [] }"
    module-write $sb sim/eval-hang 'export def link [cfg: record] { ^sleep 300; [] }'
    module-write $sb sim/eval-fine 'export def link [cfg: record] { [(file-text ($env.HOME | path join out fine.txt) "fine\n")] }'
    assert ($STEP_BOUND != $EVAL_BOUND) "bounds: a failure naming one bound would pass for the other"
    assert not ($pidfile | path exists) "bounds: a grandchild's pid from before the hung step"
    let start = date now
    let run = dot $sb [apply] {DOT_STEP_TIMEOUT: ($STEP_BOUND | to nuon), DOT_EVAL_TIMEOUT: ($EVAL_BOUND | to nuon)}
    let took = (date now) - $start
    let failures = failures-of $sb
    let pid = text-of $pidfile | default "" | str trim
    let alive = $pid != "" and ($"/proc/($pid)" | path exists)

    if $alive { ^kill -KILL $pid }

    [
        (check "bounds: a failed run" $EXIT_FAILED $run.exit_code)
        (check $"bounds: took ($took), an ordinary apply ($ordinary)" true ($took < $BOUNDS_WAIT_MAX + $BOUNDS_WORK_MAX * $ordinary))
        (check "bounds: the hung step timed out at its bound" true ($failures | any {|l|
            (($l | str starts-with "sim/hung link/step hang: ") and ($l | str contains $"timed out after ($STEP_BOUND)")
                and ($l | str contains $TIMEOUT_HINT))
        }))
        (check "bounds: the hung evaluation timed out at its bound" true ($failures | any {|l|
            ($l | str starts-with "sim/eval-hang link/eval: ") and ($l | str contains $"timed out after ($EVAL_BOUND)")
        }))
        (check "bounds: a module beside the hung evaluation evaluates" "fine\n" (text-of ($sb.out | path join fine.txt)))
        (check "bounds: the step's setsid'd grandchild is gone" {started: true, alive: false} {started: ($pid != ""), alive: $alive})
        (check "bounds: the dependent waits" ["sim/after-hang: waits on sim/hung (failed)"] (pending-of $sb))
    ]
}

def lock [sb: record]: nothing -> list<record> {
    let hold = $"export def hold [name: string] {
    let file = $env.DOT_SIM_DIR | path join $name
    date now | into int | save $\"\($file\).start\"
    sleep ($HOLD | to nuon)
    date now | into int | save $\"\($file\).end\"
}"

    for n in [a b c] {
        let meta = if $n == "c" { "" } else { "export const meta = {lock: sim-lock}\n" }
        module-write $sb $"sim/lock-($n)" $"($hold)\n($meta)export def link [cfg: record] { [\(step hold ($n)\)] }"
    }

    let run = dot $sb [apply]
    let span = {|n|
        let file = $sb.sim | path join $n
        {start: (text-of $"($file).start" | default 0 | into int), end: (text-of $"($file).end" | default 0 | into int)}
    }
    let a = do $span a
    let b = do $span b
    let c = do $span c
    # a holder that never ran has the times 0 and 0, which overlap nothing
    assert ([$a $b $c] | all { $in.start > 0 }) $"lock: a holder never ran:\n($run.stderr)"
    assert ([$a $b $c] | all { $in.end - $in.start >= ($HOLD | into int) }) $"lock: a holder let go before ($HOLD), too short to overlap"

    [
        (check "lock: apply" $EXIT_OK $run.exit_code)
        (check "lock: holders of one lock never overlap" true (($a.end <= $b.start) or ($b.end <= $a.start)))
        (check "lock: a module without it starts beside the first holder" true ($c.start < ([$a.end $b.end] | math min)))
    ]
}

const GATE = 'export def gate [] {
    let dir = $env.DOT_SIM_DIR
    "begin\n" | save --append ($dir | path join steps)
    touch ($dir | path join started)
    while not ($dir | path join release | path exists) { sleep 20ms }
    "end\n" | save --append ($dir | path join steps)
}
export def link [cfg: record] { [(step gate)] }'

def crash [sb: record]: nothing -> list<record> {
    module-write $sb sim/slow $GATE
    module-write $sb sim/after ("export const meta = {deps: [sim/slow]}\n"
        + 'export def link [cfg: record] { [(file-text ($env.HOME | path join out after.txt) "after\n")] }')
    let started = $sb.sim | path join started
    let release = $sb.sim | path join release
    assert not ($release | path exists) "crash: released from the start, no run would hold the lock"
    let first = dot-spawn $sb first [apply]
    let first_started = wait-for { $started | path exists }
    let second = dot-spawn $sb second [apply]
    let second_waits = wait-for { (text-of $second.err | default "") | str contains $LOCK_BUSY }
    let steps_while_held = text-of ($sb.sim | path join steps) | default "" | lines

    touch $release
    let codes = [(spawned-code $first) (spawned-code $second)]
    let steps = text-of ($sb.sim | path join steps) | default "" | lines
    let alternating = $steps | enumerate | all {|s| $s.item == (if $s.index mod 2 == 0 { "begin" } else { "end" }) }

    rm $started $release
    rm ($sb.out | path join after.txt)
    assert not ($started | path exists) "crash: the killed run would read as started before it was"
    module-write $sb sim/slow $"($GATE)\n# changed, evaluated again"
    let killed = dot-spawn $sb killed [apply]
    assert ($killed.pid not-in [$first.pid $second.pid]) $"crash: session ($killed.pid) is an earlier run's"
    let killed_started = wait-for { $started | path exists }

    # the session, not the group: timeout moves dot into a group of its own
    do { ^pkill -KILL --session $killed.pid } | complete | ignore
    let killed_gone = wait-for { (do { ^pgrep --session $killed.pid } | complete).exit_code != 0 }
    touch $release
    let after_crash = dot $sb [apply]
    let status = status-json $sb
    let temps = glob $"($sb.out)/**/*.dot-new.*"

    [
        (check "concurrent: the first run started its step" true $first_started)
        (check "concurrent: the second says it waits on the lock" true $second_waits)
        (check "concurrent: the second ran nothing while the first held it" [begin] $steps_while_held)
        (check "concurrent: both went through" [$EXIT_OK $EXIT_OK] $codes)
        (check "concurrent: the steps never interleaved" true ($alternating and ($steps | is-not-empty)))
        (check "crash: the killed run had started" true ($killed_started and $killed_gone))
        (check "crash: the killed run never finished" false ($killed.code | path exists))
        (check "crash: the next apply converges" {exit: $EXIT_OK, after: "after\n"} {
            exit: $after_crash.exit_code, after: (text-of ($sb.out | path join after.txt))
        })
        (check "crash: the step ran again" true (text-of ($sb.sim | path join steps) | default "" | lines | last | $in == "end"))
        (check "crash: no half-written temp left" [] $temps)
        (check "crash: status sees no failure, crash record or wait" [ok ok ok] (
            [failures crash pending] | each {|name| status-check $status $name }
        ))
    ]
}

const THEMED = 'export def theme [cfg: record, wallpaper: string] {
    let lock = $env.XDG_STATE_HOME | path join dotfiles theme.lock
    let out = $env.DOT_SIM_DIR | path join theme-lock
    [(exec probe [sh -c "flock --nonblock \"$0\" true && echo free > \"$1\" || echo held > \"$1\"" $lock $out])]
}'

def theme-lock [sb: record]: nothing -> list<record> {
    module-write $sb sim/themed $THEMED
    let wal = $sb.env.XDG_CACHE_HOME | path join wal
    mkdir $wal
    ^ln -s ($sb.repo | path join platforms local.nuon) ($wal | path join wallpaper)
    assert ($wal | path join wallpaper | path exists) "theme-lock: no wallpaper, so no theme verb runs"
    let run = dot $sb [apply]
    assert ($run.stderr !~ "waiting for it") $"theme-lock: something else held it:\n($run.stderr)"
    [(check "theme lock: held while an apply themes" {exit: $EXIT_OK, lock: "held\n"} {
        exit: $run.exit_code, lock: (text-of ($sb.sim | path join theme-lock))
    })]
}

# An enable over an off, whichever came first: the machine's off wins, is told, and either side can be undone.
def contradiction [sb: record]: nothing -> list<record> {
    let user = $sb.env.XDG_CONFIG_HOME | path join dotfiles options.nuon
    let note = "but the machine leaves sim/base off and that wins"
    module-write $sb sim/base 'export const options = {size: {type: int, default: 1, doc: "Its size", scope: user}}
export def link [cfg: record] { [(file-text ($env.HOME | path join out base.txt) $"($cfg.size)\n")] }'
    module-write $sb sim/dep $DEP
    mkdir ($user | path dirname)
    $"({sim/base: {enable: true, size: 3}} | to nuon)\n" | save $user

    module-write $sb extra/kept $EXTRA
    let dropped = dot $sb [set platform.groups "[extra]"]
    let regrouped = dot $sb [set platform.groups "[sim]"]
    assert ($dropped.stdout !~ "create") "contradiction: a group's set applied something, dot apply does"
    let shadowed = dot $sb [set --machine sim/base.size "2"]
    let off = dot $sb [set --machine sim/base.enable "false"]
    let apply = dot $sb [apply]
    let base = text-of ($sb.out | path join base.txt)
    let undone = dot $sb [set --default sim/base.enable]
    let quiet = dot $sb [plan]
    let undone_machine = dot $sb [set --machine --default sim/base.enable]

    [
        (check "contradiction: a group dropped under the profile's on is told, and comes back" {exits: [$EXIT_PENDING $EXIT_PENDING], told: true} {
            exits: [$dropped.exit_code $regrouped.exit_code], told: ($dropped.stderr | str contains $note)
        })
        (check "contradiction: a machine value the profile shadows is told" true ($shadowed.stderr | str contains "but the profile's value in"))
        (check "contradiction: the machine's off is stored over the profile's on, and told once" {exit: $EXIT_OK, told: 1} {
            exit: $off.exit_code, told: ($off.stderr | lines | where ($it | str contains $note) | length)
        })
        (check "contradiction: a module still on and depending on it is named" true ($off.stderr | str contains "depending on it: sim/dep"))
        (check "contradiction: apply goes through, the module off" {exit: $EXIT_OK, base: null, told: true} {
            exit: $apply.exit_code, base: $base, told: ($apply.stderr | str contains $note)
        })
        (check "contradiction: either side can be undone" [$EXIT_OK $EXIT_OK] [$undone.exit_code $undone_machine.exit_code])
        (check "contradiction: undone, nothing is told" false ($quiet.stderr | str contains $note))
    ]
}

def clash [sb: record]: nothing -> list<record> {
    module-write $sb sim/base $BASE_RETIRED
    module-write $sb sim/dep $DEP
    let first = dot $sb [apply]
    assert equal $first.exit_code $EXIT_OK $"clash: the first apply failed:\n($first.stderr)"
    module-write $sb sim/dep ($DEP | str replace dep.txt base.txt)
    assert ($sb.out | path join dep.txt | path exists) "clash: the dependent wrote nothing before"
    let run = dot $sb [apply]
    let named = failures-of $sb | where {|l| [sim/base sim/dep ($sb.out | path join base.txt)] | all { $in in $l } }

    [(check "clash: the changed module fails, naming both and the file, which stays" {exit: $EXIT_FAILED, named: 1, text: "base\n"} {
        exit: $run.exit_code, named: ($named | length), text: (text-of ($sb.out | path join base.txt))
    })]
}

# A sync's merge that stopped in a file dot installs: both sides in it, unmerged in the index.
def conflict [sb: record]: nothing -> list<record> {
    let source = $sb.repo | path join configs sim copied config tool.conf
    let installed = $sb.out | path join tool.conf
    let git = {|args| ^git -C $sb.repo ...$GIT ...$args | complete | ignore }
    mkdir ($source | path dirname)
    module-write $sb sim/copied 'export def link [cfg: record] { [(file-copy config/tool.conf ($env.HOME | path join out tool.conf))] }'
    "base\n" | save $source
    let first = dot $sb [apply]
    assert equal (text-of $installed) "base\n" $"conflict: the first apply installed nothing:\n($first.stderr)"

    do $git [add --all]
    do $git [commit --quiet --message base]
    do $git [checkout --quiet -b other]
    "other\n" | save --force $source
    do $git [commit --quiet --all --message other]
    do $git [checkout --quiet -]
    "ours\n" | save --force $source
    do $git [commit --quiet --all --message ours]
    do $git [merge other]
    assert (text-of $source | str contains "<<<<<<< ") "conflict: the merge went through, so it tests nothing"
    assert (^git -C $sb.repo ls-files --unmerged | is-not-empty) "conflict: git lists nothing unmerged"
    let refused = dot $sb [apply]
    let kept = text-of $installed
    # resolved in the file, not yet added
    "both\n" | save --force $source
    let resolved = dot $sb [apply]

    [
        (check "conflict: apply refuses, naming the file, and installs no marker" {exit: $EXIT_FAILED, named: true, text: "base\n"} {
            exit: $refused.exit_code, named: ($refused.stderr | str contains "configs/sim/copied/config/tool.conf"), text: $kept
        })
        (check "conflict: resolved in the file, apply goes through" {exit: $EXIT_OK, text: "both\n"} {
            exit: $resolved.exit_code, text: (text-of $installed)
        })
    ]
}

# only: the scenarios to run, all without; --keep leaves the scratch checkouts for a look
def main [...only: string, --keep] {
    if (which unshare rsync git pkill | length) < 4 { print --stderr "sim.test: warn: skipped, needs unshare, rsync, git and pkill"; return }

    if (do { ^unshare --user --map-current-user --net true } | complete).exit_code != 0 {
        print --stderr "sim.test: warn: skipped, no user namespaces"
        return
    }

    let root = mktemp --directory --tmpdir dot-sim-test-XXXXXX
    let start = date now

    let rows = try {
        let template = template-build $root

        let scenarios = [
            {name: due, groups: [sim], run: {|sb| due $sb }}
            {name: converge, groups: [], run: {|sb| converge $sb }}
            {name: scheduler, groups: [sim late], run: {|sb| scheduler $sb }}
            {name: network, groups: [sim], run: {|sb| network $sb }}
            {name: fetch, groups: [sim], run: {|sb| fetch $sb }}
            {name: fetch-git, groups: [sim], run: {|sb| fetch-git $sb }}
            {name: replan, groups: [sim], run: {|sb| replan $sb }}
            {name: bounds, groups: [sim], run: {|sb| bounds $sb }}
            {name: lock, groups: [sim], run: {|sb| lock $sb }}
            {name: crash, groups: [sim], run: {|sb| crash $sb }}
            {name: theme-lock, groups: [sim], run: {|sb| theme-lock $sb }}
            {name: contradiction, groups: [sim], run: {|sb| contradiction $sb }}
            {name: clash, groups: [sim], run: {|sb| clash $sb }}
            {name: conflict, groups: [sim], run: {|sb| conflict $sb }}
        ]

        let unknown = $only | where $it not-in $scenarios.name
        assert ($unknown | is-empty) $"no scenario ($unknown | str join ' '), one of ($scenarios.name | str join ' ')"
        assert equal ($scenarios.name | uniq) $scenarios.name "two scenarios of one name share their checkout"

        $scenarios | where { ($only | is-empty) or $in.name in $only } | par-each {|s|
            let sb = sandbox-create $root $template $s.name $s.groups
            do $s.run $sb
        } | flatten
    } catch {|e|
        rm --recursive --force $root
        error make {msg: $"sim.test: ($e.rendered)"}
    }

    assert ($rows | is-not-empty) "sim.test: no scenario checked anything"
    let took = (date now) - $start
    if $keep { print --stderr $"sim.test: kept ($root)" } else { rm --recursive --force $root }
    checks-exit sim.test $rows --took $took --budget $TEST_TIME_MAX
}
