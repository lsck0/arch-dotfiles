#!/usr/bin/env -S nu --no-config-file
# dot as the user runs it, offline in a scratch checkout with a fixture tree, one per scenario, all at once.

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
# a hung step: its bound, TERM's grace, the scheduler's poll; a hung evaluation: the batch, then itself alone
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

    ^git -C $repo init --quiet
    ^git -C $repo add --all
    ^git -C $repo ...$GIT commit --quiet --message sim

    $repo
}

# A scenario's checkout, HOME and scratch; groups are the platform's.
def sandbox-create [root: path, template: path, name: string, groups: list<string>]: nothing -> record {
    let base = $root | path join $name
    let repo = $base | path join repo

    mkdir $base
    ^cp -a $template $repo
    # no groups: every group under configs/
    {hostname: sim, form_factor: desktop} | if ($groups | is-empty) { $in } else { insert groups $groups } | to nuon | save ($repo | path join platforms local.nuon)
    let home = $base | path join home
    let dirs = {HOME: $home, XDG_CONFIG_HOME: ($home | path join .config), XDG_STATE_HOME: ($home | path join .local state), XDG_CACHE_HOME: ($home | path join .cache), XDG_DATA_HOME: ($home | path join .local share), XDG_RUNTIME_DIR: ($base | path join runtime), TMPDIR: ($base | path join tmp), DOT_SIM_DIR: ($base | path join sim)}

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
    let dir = $sb.repo | path join configs $id
    mkdir $dir
    $"use module.nu *\n($body)\n" | save --force ($dir | path join mod.nu)
}

def dot-argv [sb: record, words: list<string>, vars: record]: nothing -> list<string> {
    let env_vars = $sb.env | merge $vars | items {|k, v| $"($k)=($v)" }
    [timeout --kill-after $"($RUN_GRACE / 1sec)" $"($RUN_MAX / 1sec)" env -i ...$env_vars unshare --user --map-current-user --net $nu.current-exe --no-config-file ($sb.repo | path join scripts lib pipeline-cli.nu) ...$words]
}

# dot <words> in the checkout, offline, the scenario's env with vars over it.
def dot [sb: record, words: list<string>, vars: record = {}]: nothing -> record {
    let argv = dot-argv $sb $words $vars
    do { cd $sb.repo; ^$argv.0 ...($argv | skip 1) | complete }
}

# dot <words> in a session of its own, its output and exit code into files named name: {pid, out, err, code}.
def dot-spawn [sb: record, name: string, words: list<string>]: nothing -> record {
    let files = {out: ($sb.sim | path join $"($name).out"), err: ($sb.sim | path join $"($name).err"), code: ($sb.sim | path join $"($name).code")}
    let argv = dot-argv $sb $words {}
    let pid = do { cd $sb.repo; ^bash -c $SPAWN $files.code $files.out $files.err ...$argv } | str trim
    $files | insert pid $pid
}

def wait-for [cond: closure]: nothing -> bool {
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
    open --raw $run.code | str trim | into int
}

def text-of [file: path]: nothing -> any { if ($file | path exists) { open --raw $file } }

def failures-of [sb: record]: nothing -> list<string> {
    let file = $sb.repo | path join FAILURES.config
    if ($file | path exists) { open --raw $file | lines | where $it != "" } else { [] }
}

def pending-of [sb: record]: nothing -> list<string> {
    let file = $sb.state | path join modules-pending
    if ($file | path exists) { open --raw $file | lines | where $it != "" | sort } else { [] }
}

def record-of [sb: record, id: string]: nothing -> any {
    try { open ($sb.state | path join modules $id link.nuon) } catch { null }
}

def status-json [sb: record]: nothing -> record {
    let run = dot $sb [status --json]
    try { $run.stdout | from json } catch { {error: ($run.stderr | str trim)} }
}

def status-check [status: record, check: string]: nothing -> any {
    $status.checks? | default [] | where check == $check | get --optional 0.level
}

def preserved-of [sb: record, target: path]: nothing -> list<string> {
    glob $"($sb.state)/preserved($target).*" | sort | each { open --raw $in }
}

const BASE_FULL = 'export def link [cfg: record] {
    let out = $env.HOME | path join out
    [(file-text ($out | path join base.txt) "base\n") (file-text ($out | path join taken taken.txt) "managed\n") (file-text ($out | path join lone nested file.txt) "lone\n")]
}'
const BASE_RETIRED = 'export def link [cfg: record] { [(file-text ($env.HOME | path join out base.txt) "base\n")] }'
const EXTRA = 'export def link [cfg: record] { [(file-text ($env.HOME | path join out extra.txt) "extra\n")] }'
const DEP = 'export const meta = {deps: [sim/base]}
export def link [cfg: record] { [(file-text ($env.HOME | path join out dep.txt) "dep\n")] }'

def converge [sb: record]: nothing -> list<record> {
    module-write $sb sim/base $BASE_FULL
    module-write $sb sim/dep $DEP
    module-write $sb extra/kept $EXTRA
    let taken = $sb.out | path join taken taken.txt
    let base = $sb.out | path join base.txt

    mkdir ($taken | path dirname)
    "original\n" | save $taken
    let first = dot $sb [apply]
    let wrote = [base.txt taken/taken.txt lone/nested/file.txt dep.txt extra.txt] | each {|f| text-of ($sb.out | path join $f) }
    let recorded = record-of $sb sim/base
    let ledger = text-of ($sb.state | path join ledger) | default "" | lines
    let taken_aside = preserved-of $sb $taken
    let again = dot $sb [plan]

    "hand\n" | save --force $base
    let drift_plan = dot $sb [plan]
    let drift_apply = dot $sb [apply]
    let drift_kept = text-of $base
    let drift_status = status-json $sb
    let forced = dot $sb [apply --force]
    let forced_text = text-of $base

    "{input: \"abc" | save --force ($sb.state | path join modules sim dep link.nuon)
    let truncated_plan = dot $sb [plan]
    let truncated_apply = dot $sb [apply]
    let rerecorded = record-of $sb sim/dep | get --optional outputs.target

    module-write $sb sim/base $BASE_RETIRED
    let retired = dot $sb [apply]
    rm --recursive ($sb.repo | path join configs sim dep) ($sb.repo | path join configs extra)
    let gone = dot $sb [apply]
    let status = status-json $sb

    [
        (check "converge: first apply" {exit: $EXIT_OK, stderr_crash: false} {exit: $first.exit_code, stderr_crash: ($first.stderr | str contains panic)})
        (check "converge: every file written" ["base\n" "managed\n" "lone\n" "dep\n" "extra\n"] $wrote)
        (check "converge: a file dot never wrote is preserved aside" ["original\n"] $taken_aside)
        (check "converge: a login's first apply ends its fresh state for migrations" true ("initialised user" in $ledger))
        (check "converge: the record's time is the clock's" $NOW ($recorded.time? | default "" | into datetime | format date "%+"))
        (check "converge: a second plan has nothing to apply" "nothing to apply" ($again.stdout | str trim))
        (check "drift: plan names it" true ($drift_plan.stdout =~ $'drift\s+($base)'))
        (check "drift: apply keeps a hand edit" {exit: $EXIT_OK, text: "hand\n"} {exit: $drift_apply.exit_code, text: $drift_kept})
        (check "drift: status lists it changed since its apply" [[module target]; [sim/base $base]] ($drift_status.drift? | default [] | select --optional module target))
        (check "drift: apply --force puts it back, the edit preserved" {exit: $EXIT_OK, text: "base\n", aside: ["hand\n"]} {exit: $forced.exit_code, text: $forced_text, aside: (preserved-of $sb $base)})
        (check "truncated record: plan and apply go through" [$EXIT_OK $EXIT_OK] [$truncated_plan.exit_code $truncated_apply.exit_code])
        (check "truncated record: recorded again" [($sb.out | path join dep.txt)] $rerecorded)
        (check "retired: the original comes back into its emptied dir" {exit: $EXIT_OK, text: "original\n"} {exit: $retired.exit_code, text: (text-of $taken)})
        (check "retired: an emptied dir is pruned" false ($sb.out | path join lone | path exists))
        (check "deleted module: its file removed" {exit: $EXIT_OK, there: false} {exit: $gone.exit_code, there: ($sb.out | path join dep.txt | path exists)})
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
    module-write $sb sim/broken-nopkg $"export const meta = {packages: {pacman: [($ABSENT_PACKAGE)]}}\nexport def link [cfg: record] { error make {msg: \"sim broke too\"} }"
    module-write $sb sim/nopkg $"export const meta = {packages: {pacman: [($ABSENT_PACKAGE)]}}\n(do $file nopkg)"
    module-write $sb sim/uses-nopkg $"export const meta = {deps: [sim/nopkg]}\n(do $file uses-nopkg)"
    module-write $sb sim/chain $"export const meta = {deps: [sim/uses-nopkg]}\n(do $file chain)"
    module-write $sb sim/broken 'export def link [cfg: record] { error make {msg: "sim broke at eval"} }'
    module-write $sb sim/uses-broken $"export const meta = {deps: [sim/broken]}\n(do $file uses-broken)"
    module-write $sb sim/fail $"export def link [cfg: record] { [\(exec tool [($ABSENT_TOOL)]\)] }"
    module-write $sb sim/uses-fail $"export const meta = {deps: [sim/fail]}\n(do $file uses-fail)"
    module-write $sb late/ordered (do $file ordered)
    "sim\n" | save ($sb.repo | path join configs late dependencies.txt)
    let run = dot $sb [apply]
    let failures = failures-of $sb
    let pending = pending-of $sb
    let written = [fine uses-fine nopkg uses-nopkg chain uses-broken uses-fail ordered] | each {|n| {$n: ($sb.out | path join $"($n).txt" | path exists)} } | into record

    module-write $sb sim/fail 'export def link [cfg: record] { [(exec tool ["true"])] }'
    let fixed = dot $sb [apply sim/fail]

    [
        (check "scheduler: a failure wins over pending" $EXIT_FAILED $run.exit_code)
        (check "scheduler: one FAILURES line per failed module" [sim/broken sim/broken-nopkg sim/fail] ($failures | each { split row " " | first } | sort))
        (check "scheduler: the eval error is its line" true ($failures | any { str starts-with "sim/broken link/eval: " }))
        (check "scheduler: the missing tool is named" true ($failures | any {|l| ($l | str starts-with "sim/fail link/exec tool: ") and ($l | str contains $"($ABSENT_TOOL) not installed") }))
        (check "scheduler: pending lines" [
            $"sim/broken-nopkg: packages missing: ($ABSENT_PACKAGE); dot apply --packages"
            $"sim/chain: waits on sim/uses-nopkg \(pending\)"
            $"sim/nopkg: packages missing: ($ABSENT_PACKAGE); dot apply --packages"
            "sim/uses-broken: waits on sim/broken (failed)"
            "sim/uses-fail: waits on sim/fail (failed)"
            "sim/uses-nopkg: waits on sim/nopkg (pending)"
        ] $pending)
        (check "scheduler: only the free modules wrote" {fine: true, uses-fine: true, nopkg: false, uses-nopkg: false, chain: false, uses-broken: false, uses-fail: false, ordered: true} $written)
        (check "partial: the fixed module goes through" true ($fixed.exit_code != $EXIT_FAILED))
        (check "partial: its FAILURES line goes, the others stay" [sim/broken sim/broken-nopkg] (failures-of $sb | each { split row " " | first } | sort))
        (check "partial: holds on it go, the rest stay" false (pending-of $sb | any { str starts-with "sim/uses-fail:" }))
        (check "partial: other pending lines kept" true (pending-of $sb | any { str starts-with "sim/nopkg:" }))
    ]
}

const STEPS = 'export def mark [file: string] { touch $file }
export def refuse [code: string] { error make {msg: $"git fetch of https://example.invalid failed: fatal: unable to access: The requested URL returned error: ($code)"} }'

def network [sb: record]: nothing -> list<record> {
    let out = $sb.out
    let step_module = {|id, decl, deps| module-write $sb $id $"($STEPS)\nexport const meta = {deps: ($deps | to nuon)}\nexport def link [cfg: record] { [\(($decl)\)] }" }

    do $step_module sim/fetch $"step mark ($out | path join fetched | to nuon) --network" []
    do $step_module sim/uses-fetch $"step mark ($out | path join used | to nuon)" [sim/fetch]
    do $step_module sim/outage "step refuse '503' --network" []
    do $step_module sim/gone "step refuse '404' --network" []
    do $step_module sim/local "step refuse '503'" []
    let source = $out | path join source
    do $step_module sim/requires $"step mark ($out | path join built | to nuon) --requires ($source | to nuon)" []
    let offline = dot $sb [apply] {DOT_NETWORK_PROBE_URL: $"file://($sb.sim)/unreachable"}
    let offline_pending = pending-of $sb
    let offline_failures = failures-of $sb | each { split row " " | first }
    let offline_ran = [fetched used] | each {|f| $out | path join $f | path exists }
    let online = dot $sb [apply]
    let online_pending = pending-of $sb
    let online_failures = failures-of $sb | each { split row " " | first } | sort
    let online_ran = [fetched used built] | each {|f| $out | path join $f | path exists }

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
        (check "online: a remote's 503 waits" ["sim/outage: the remote answered 503, retried on the next apply" $"sim/requires: waits on ~/out/source, not there yet"] $online_pending)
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
    {url: $"file://($tarball)", sha256: (open --raw $tarball | hash sha256)}
}

def fetch-module [sb: record, archive: record, member: string = "tree"]: nothing -> nothing {
    let dest = $sb.out | path join tree
    module-write $sb sim/fetched $"export def link [cfg: record] { [\(fetch-file ($archive.url | to nuon) ($archive.sha256 | to nuon) ($dest | to nuon) --extract ($member | to nuon)\)] }"
}

def fetch [sb: record]: nothing -> list<record> {
    let file = $sb.out | path join tree file.txt
    fetch-module $sb (archive-make $sb v1 "one\n")
    let first = dot $sb [apply]
    let fetched = text-of $file
    let again = dot $sb [plan]

    rm --recursive ($sb.out | path join tree)
    # what a run killed mid-extract leaves beside dest
    let stale = $sb.out | path join tree.dot-extract
    mkdir ($stale | path join tree)
    "stale\n" | save ($stale | path join tree stale.txt)
    let deleted_apply = dot $sb [apply]
    let restored = text-of $file
    let leftover = $sb.out | path join tree stale.txt | path exists

    fetch-module $sb (archive-make $sb v2 "two\n")
    let bumped = dot $sb [apply]
    let bumped_text = text-of $file

    fetch-module $sb (archive-make $sb v3 "three\n") no-such-member
    let missing = dot $sb [apply]

    [
        (check "fetch: first apply extracts the member" {exit: $EXIT_OK, text: "one\n"} {exit: $first.exit_code, text: $fetched})
        (check "fetch: a second plan has nothing to apply" "nothing to apply" ($again.stdout | str trim))
        (check "fetch: apply restores a deleted dest" {exit: $EXIT_OK, text: "one\n"} {exit: $deleted_apply.exit_code, text: $restored})
        (check "fetch: a killed run's extract dir is not merged into dest" false $leftover)
        (check "fetch: a new pin replaces the old dest" {exit: $EXIT_OK, text: "two\n"} {exit: $bumped.exit_code, text: $bumped_text})
        (check "fetch: a missing member fails its module, the old dest kept" {exit: $EXIT_FAILED, text: "two\n"} {exit: $missing.exit_code, text: (text-of $file)})
        (check "fetch: the failure names its module" true (failures-of $sb | any { str starts-with "sim/fetched" }))
        (check "fetch: no extract dir left, failed or not" [] (glob $"($sb.out)/*.dot-*"))
    ]
}

# A repo of two commits, file.txt "one" then "two", beside the scenario: their hashes.
def repo-make [sb: record]: nothing -> list<string> {
    let src = $sb.sim | path join src
    ^git init --quiet $src
    # a pin that is not the tip is fetched by its hash
    ^git -C $src config uploadpack.allowAnySHA1InWant true

    ["one\n" "two\n"] | each {|text|
        $text | save --force ($src | path join file.txt)
        ^git -C $src add file.txt
        ^git -C $src ...$GIT commit --quiet --message $text
        ^git -C $src rev-parse HEAD | str trim
    }
}

def fetch-git-module [sb: record, commit: string]: nothing -> nothing {
    let url = $"file://($sb.sim | path join src)"
    module-write $sb sim/cloned $"export def link [cfg: record] { [\(fetch-git ($url | to nuon) ($commit | to nuon) ($sb.out | path join checkout | to nuon)\)] }"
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
    let deleted_apply = dot $sb [apply]
    let restored = text-of $file

    # a commit made in the checkout moves it off its pin; an unchanged module is fresh and never looks, so its file
    # changes beside the pin, as any edit of a module does
    "moved\n" | save --force $file
    ^git -C $checkout ...$GIT commit --quiet --all --message moved
    "# edited\n" | save --append ($sb.repo | path join configs sim cloned mod.nu)
    let moved_apply = dot $sb [apply]
    let moved_back = text-of $file

    fetch-git-module $sb $commits.1
    let bumped = dot $sb [apply]

    [
        (check "fetch-git: first apply checks out the pin" {exit: $EXIT_OK, text: "one\n"} {exit: $first.exit_code, text: $fetched})
        (check "fetch-git: a second plan has nothing to apply" "nothing to apply" ($again.stdout | str trim))
        (check "fetch-git: apply restores a deleted checkout" {exit: $EXIT_OK, text: "one\n"} {exit: $deleted_apply.exit_code, text: $restored})
        (check "fetch-git: an evaluated module returns a checkout moved off its pin" {exit: $EXIT_OK, text: "one\n"} {exit: $moved_apply.exit_code, text: $moved_back})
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

    module-write $sb sim/maker ($MAKER | str replace --all VERSION v1)
    module-write $sb sim/reader $READER
    module-write $sb sim/bystander $BYSTANDER
    let first = dot $sb [apply]
    let read = text-of $reader
    let again = dot $sb [plan]
    let before_idle = do $evals
    let idle = dot $sb [apply]
    let idle_evals = (do $evals) - $before_idle

    # only the dependency changes: its dependent is fresh, so replanned or left stale
    module-write $sb sim/maker ($MAKER | str replace --all VERSION v2)
    let bumped = dot $sb [apply]

    [
        (check "replan: one apply converges a dependent on what its dependency made" {exit: $EXIT_OK, text: "v1\n"} {exit: $first.exit_code, text: $read})
        (check "replan: a second plan has nothing to apply" "nothing to apply" ($again.stdout | str trim))
        (check "replan: a dependent unaffected by it is still written" "by\n" (text-of ($sb.out | path join bystander.txt)))
        (check "replan: an apply that changes nothing evaluates no dependent" {exit: $EXIT_OK, evals: 0} {exit: $idle.exit_code, evals: $idle_evals})
        (check "replan: a dependency's change reaches its fresh dependent in one apply" {exit: $EXIT_OK, text: "v2\n"} {exit: $bumped.exit_code, text: (text-of $reader)})
    ]
}

const HANG = 'export def hang [pidfile: string] { ^sh -c $"setsid sleep 300 & echo $! > ($pidfile); sleep 300" }
export def link [cfg: record] { [(step hang ($env.DOT_SIM_DIR | path join grandchild.pid))] }'

def bounds [sb: record]: nothing -> list<record> {
    let pidfile = $sb.sim | path join grandchild.pid
    module-write $sb sim/ordinary 'export def link [cfg: record] { [(file-text ($env.HOME | path join out ordinary.txt) "ordinary\n")] }'
    let ordinary = timeit { dot $sb [apply] }
    module-write $sb sim/hung $HANG
    module-write $sb sim/after-hang "export const meta = {deps: [sim/hung]}\nexport def link [cfg: record] { [] }"
    module-write $sb sim/eval-hang 'export def link [cfg: record] { ^sleep 300; [] }'
    module-write $sb sim/eval-fine 'export def link [cfg: record] { [(file-text ($env.HOME | path join out fine.txt) "fine\n")] }'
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
        (check "bounds: the hung step timed out at its bound" true ($failures | any {|l| ($l | str starts-with "sim/hung link/step hang: ") and ($l | str contains $"timed out after ($STEP_BOUND)") and ($l | str contains $TIMEOUT_HINT) }))
        (check "bounds: the hung evaluation timed out at its bound" true ($failures | any {|l| ($l | str starts-with "sim/eval-hang link/eval: ") and ($l | str contains $"timed out after ($EVAL_BOUND)") }))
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
    let span = {|n| let f = $sb.sim | path join $n; {start: (text-of $"($f).start" | default 0 | into int), end: (text-of $"($f).end" | default 0 | into int)} }
    let a = do $span a
    let b = do $span b
    let c = do $span c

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
    module-write $sb sim/after "export const meta = {deps: [sim/slow]}\nexport def link [cfg: record] { [(file-text ($env.HOME | path join out after.txt) \"after\\n\")] }"
    let started = $sb.sim | path join started
    let release = $sb.sim | path join release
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
    module-write $sb sim/slow $"($GATE)\n# changed, evaluated again"
    let killed = dot-spawn $sb killed [apply]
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
        (check "crash: the next apply converges" {exit: $EXIT_OK, after: "after\n"} {exit: $after_crash.exit_code, after: (text-of ($sb.out | path join after.txt))})
        (check "crash: the step ran again" true (text-of ($sb.sim | path join steps) | default "" | lines | last | $in == "end"))
        (check "crash: no half-written temp left" [] $temps)
        (check "crash: status sees no failure, crash record or wait" [ok ok ok] [(status-check $status failures) (status-check $status crash) (status-check $status pending)])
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
            {name: converge, groups: [], run: {|sb| converge $sb }}
            {name: scheduler, groups: [sim late], run: {|sb| scheduler $sb }}
            {name: network, groups: [sim], run: {|sb| network $sb }}
            {name: fetch, groups: [sim], run: {|sb| fetch $sb }}
            {name: fetch-git, groups: [sim], run: {|sb| fetch-git $sb }}
            {name: replan, groups: [sim], run: {|sb| replan $sb }}
            {name: bounds, groups: [sim], run: {|sb| bounds $sb }}
            {name: lock, groups: [sim], run: {|sb| lock $sb }}
            {name: crash, groups: [sim], run: {|sb| crash $sb }}
        ]

        $scenarios | where { ($only | is-empty) or $in.name in $only } | par-each {|s|
            let sb = sandbox-create $root $template $s.name $s.groups
            do $s.run $sb
        } | flatten
    } catch {|e|
        rm --recursive --force $root
        error make {msg: $"sim.test: ($e.rendered)"}
    }

    let took = (date now) - $start
    if $keep { print --stderr $"sim.test: kept ($root)" } else { rm --recursive --force $root }
    checks-exit sim.test $rows --took $took --budget $TEST_TIME_MAX
}
