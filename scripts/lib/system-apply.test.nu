#!/usr/bin/env -S nu --no-config-file
# Against a fake pacman -Sp; no argument of root's entry is evaluated as code, no command takes a value-taking flag.
use system-apply.nu [sync-errors-parse packages-resolve mirror-awaited stages-exit secrets-refused adduser-wrapper]
use state.nu [EXIT_ABORTED EXIT_PENDING]
use modules.nu [modules-packages]
use std/assert

const EXTRA_UNRESOLVABLE = "lsck0-vm-test-unresolvable"
const REPO_DB = {
    bash: []
    git: [bash]
    bugwarrior: [python python-lockfile]
    python: []
    taskwarrior-tui: [task]
    task: [libtask]
    libtask: [python-lockfile]
    zsh: []
}

def fake-sp [targets: list<string>]: nothing -> record {
    let unknown = $targets | where $it not-in ($REPO_DB | columns)

    if ($unknown | is-not-empty) {
        return {ok: false, output: ($unknown | each { $"error: target not found: ($in)" })}
    }

    mut todo = $targets
    mut seen = []
    mut broken = []

    while ($todo | is-not-empty) {
        let name = $todo | first
        $todo = $todo | skip 1
        if $name in $seen { continue }
        $seen = $seen | append $name

        for dep in ($REPO_DB | get $name) {
            if $dep in ($REPO_DB | columns) { $todo = $todo | append $dep } else { $broken = $broken | append {dep: $dep, by: $name} }
        }
    }

    if ($broken | is-empty) { return {ok: true, output: $seen} }
    let warnings = $broken | each { $"warning: cannot resolve \"($in.dep)\", a dependency of \"($in.by)\"" }
    let colon = $broken | each { $":: unable to satisfy dependency '($in.dep)' required by ($in.by)" }

    {ok: false, output: ($warnings ++ ["error: failed to prepare transaction (could not satisfy dependencies)"] ++ $colon)}
}

def parse-cases []: nothing -> nothing {
    let out = [
        "error: target not found: nonexistent"
        "warning: cannot resolve \"python-lockfile\", a dependency of \"bugwarrior\""
        "error: failed to prepare transaction (could not satisfy dependencies)"
        ":: unable to satisfy dependency 'python-lockfile>=0.12' required by bugwarrior"
    ]

    let got = sync-errors-parse $out
    assert equal $got.not_found [nonexistent] $"parse not_found: ($got.not_found | to nuon)"
    assert equal $got.unsatisfied [{dep: "python-lockfile>=0.12", by: bugwarrior}] $"parse unsatisfied: ($got.unsatisfied | to nuon)"
}

def resolve-cases []: nothing -> nothing {
    let filler = [bash git python zsh]

    let cases = [
        [name targets kept dropped];
        [clean $filler $filler []]
        ["not found next to a resolvable one" [nonexistent bash] [bash] [nonexistent]]
        ["declared one needs a missing dependency" [bugwarrior bash] [bash] [bugwarrior]]
        ["only a transitive dependency misses one" ([taskwarrior-tui] ++ $filler) $filler [taskwarrior-tui]]
        ["all at once" ([nonexistent bugwarrior taskwarrior-tui] ++ $filler) $filler [nonexistent bugwarrior taskwarrior-tui]]
        ["nothing resolves" [nonexistent] [] [nonexistent]]
    ]

    for c in $cases {
        let r = packages-resolve $c.targets {|t| fake-sp $t }
        assert equal $r.kept $c.kept $"resolve ($c.name): kept ($r.kept | to nuon), wants ($c.kept | to nuon)"

        if ($r.dropped.name? | default [] | sort) != ($c.dropped | sort) {
            error make {msg: $"resolve ($c.name): dropped ($r.dropped | to nuon), wants ($c.dropped | to nuon)"}
        }

        assert not ($r.dropped | any { $in.why | is-empty }) $"resolve ($c.name): a drop without its reason"
    }

    # an error of another kind (a conflict) drops nothing: the install pass reports it
    let stuck = packages-resolve [bash] {|t| {ok: false, output: ["error: unresolvable package conflicts detected"]} }
    assert equal $stuck {kept: [bash], dropped: []} $"resolve conflict: ($stuck | to nuon)"
}

# the platform's extra_packages reach the pass in the same list as the modules', so one that does not resolve drops alone
def extra-cases []: nothing -> nothing {
    let module = {
        id: g/m, dir: "/nonexistent", native: [], selected: true, broken: false, cfg: {enable: true}
        meta: {deps: [], packages: {pacman: [git], native: [], flatpak: {}, nix: []}, serial: false}
    }

    let platform = {form_factor: desktop, extra_packages: [$EXTRA_UNRESOLVABLE zsh]}
    let declared = modules-packages [$module] $platform

    assert ($EXTRA_UNRESOLVABLE in $declared.pacman) $"extra_packages not declared: ($declared.pacman | to nuon)"
    let r = packages-resolve $declared.pacman {|t| fake-sp $t }
    assert equal $r.dropped.name [$EXTRA_UNRESOLVABLE] $"extra dropped: ($r.dropped | to nuon)"
    assert equal ($r.kept | sort) [git zsh] $"extra kept: ($r.kept | to nuon)"
}

def awaited-cases []: nothing -> nothing {
    let now = 2026-11-15T20:40:00+01:00
    let asked_before = "2026-11-14T16:00:00+01:00"
    let built = 2026-11-15T12:02:00+01:00

    let cases = [
        [name names recorded built awaited failed];
        ["first seen after the build" [new] [] $built [new] []]
        ["a build since the first ask still lacks it" [typo] [$"typo ($asked_before)"] $built [] [typo]]
        ["asked after the build, on a later run" [new] ["new 2026-11-15T20:21:00+01:00"] $built [new] []]
        ["no lsck0 database" [new] [] null [] [new]]
        ["one of each" [new typo] [$"typo ($asked_before)"] $built [new] [typo]]
        ["nothing lacking" [] [$"gone ($asked_before)"] $built [] []]
    ]

    for c in $cases {
        let got = mirror-awaited $c.names $c.recorded $c.built $now
        assert equal $got.awaited $c.awaited $"awaited ($c.name): ($got | to nuon)"
        assert equal $got.failed $c.failed $"awaited ($c.name): failed ($got | to nuon)"
        assert equal ($got.record | each { split row " " | first }) $c.names $"awaited ($c.name): records ($got.record | to nuon)"
    }

    # the first ask is kept, so a later build can outdate it
    let kept = mirror-awaited [typo] [$"typo ($asked_before)"] null $now
    assert equal $kept.record [$"typo ($asked_before)"] $"awaited: the first ask moved: ($kept.record | to nuon)"
}

def exit-cases []: nothing -> nothing {
    let cases = [
        [codes wants];
        [[0 0 0] 0]
        [[$EXIT_PENDING 0 0] $EXIT_PENDING]
        [[0 0 $EXIT_PENDING] $EXIT_PENDING]
        [[1 0 $EXIT_PENDING] 1]
        [[0 1 0] 1]
        [[$EXIT_ABORTED] $EXIT_ABORTED]
        [[0 130] 1]
    ]

    for c in $cases { assert equal (stages-exit $c.codes) $c.wants $"exit of ($c.codes | to nuon)" }
}

# root's set takes its value on stdin: in argv nu refuses a bare true, null or -1 before main runs
def set-cases []: nothing -> nothing {
    let entry = $env.FILE_PWD | path join system-apply.nu
    let values = [true null -1]

    for value in $values {
        let json = $value | to json --raw
        let run = $json | ^$nu.current-exe --no-config-file $entry set foo.bar | complete
        assert ($run.stderr | str contains "run as root") $"set: ($json) on stdin never reached main: ($run.stderr)"
        assert equal ($json | ^cat | from json) $value $"set: ($json) does not round-trip through stdin"
    }

    let defaulted = ^$nu.current-exe --no-config-file $entry set foo.bar --default | complete
    assert ($defaulted.stderr | str contains "run as root") $"set --default never reached main: ($defaulted.stderr)"
}

# A --wrapped main evaluates `--flag=(expr)` before its body, here as root; each command must leave no marker.
def argv-cases []: nothing -> nothing {
    let entry = $env.FILE_PWD | path join system-apply.nu
    let wrapped = open --raw $entry | lines | where $it =~ '^\s*(export )?def .*--wrapped.*\bmain\b'

    assert ($wrapped | is-empty) $"system-apply.nu has a --wrapped main: ($wrapped | to nuon)"
    let valued = open --raw $entry | lines | where $it =~ '^\s*def "main[^"]*" \[.*--[a-z-]+(\(-[a-z]\))?\s*:'
    assert ($valued | is-empty) $"system-apply.nu has a command with a value-taking flag: ($valued | to nuon)"
    let dir = mktemp --directory --tmpdir system-apply-argv-XXXXXX
    let marker = $dir | path join evaluated
    let expr = $"\(touch ($marker); true\)"
    let sha = "0123456789abcdef0123456789abcdef01234567"

    let calls = [
        [$"--force=($expr)"]
        [apply $sha config $"--force=($expr)"]
        [apply $sha config $"--unattended=($expr)" $"--yes=($expr)"]
        [apply $sha config --run $expr]
        [apply $sha config $"--run=($expr)"]
        [apply $sha config $expr]
        [apply $sha config $expr $"--yes=($expr)"]
        [apply $expr $expr]
        [install $"--unattended=($expr)" $"--yes=($expr)"]
        [config $"--unattended=($expr)" $"--force=($expr)"]
        [packages $"--yes=($expr)" $"--unattended=($expr)"]
        [module $expr]
        [migrate $"--baseline=($expr)"]
        [adduser $expr $"--profile=($expr)"]
        [adduser $expr $expr]
        [adduser $expr --profile $expr]
    ]

    for call in $calls {
        let run = ^$nu.current-exe --no-config-file $entry ...$call | complete
        let evaluated = $marker | path exists

        if $evaluated { rm --recursive --force $dir }
        assert (not $evaluated) $"argv: ($call | str join ' ') was evaluated before the command ran"
        assert ($run.exit_code != 0) $"argv: ($call | str join ' ') ran as a user, exit 0"
    }

    rm --recursive --force $dir
}

def secrets-cases []: nothing -> nothing {
    let allowed = [token wg/lab.conf]

    let cases = [
        [name handed refused];
        ["only what is declared" [{name: token, type: file} {name: wg/lab.conf, type: file}] []]
        ["an undeclared file" [{name: token, type: file} {name: ssh/id, type: file}] [ssh/id]]
        ["a link under a declared name" [{name: token, type: symlink}] [token]]
        ["a fifo" [{name: wg/lab.conf, type: fifo}] [wg/lab.conf]]
        ["a declared name's sibling" [{name: wg/other.conf, type: file}] [wg/other.conf]]
        ["nothing handed" [] []]
    ]

    for c in $cases { assert equal (secrets-refused $c.handed $allowed) $c.refused $"secrets ($c.name)" }
    assert equal (secrets-refused [{name: token, type: file}] []) [token] "secrets: with nothing declared a file is kept"
}

# The installed adduser-dotfiles, as root (a stand-in id) with a stand-in nu that prints the argv it was given.
def wrapper-cases []: nothing -> nothing {
    let dir = mktemp --directory --tmpdir system-apply-wrapper-XXXXXX
    let bin = $dir | path join bin

    mkdir $bin
    "#!/bin/sh\necho 0\n" | save ($bin | path join id)
    "#!/bin/sh\nprintf '%s\\n' \"$@\"\n" | save ($dir | path join nu)
    let wrapper = $dir | path join adduser-dotfiles
    adduser-wrapper ($dir | path join nu) /entry.nu | save $wrapper
    ^chmod 755 ($bin | path join id) ($dir | path join nu) $wrapper
    let head = [--no-config-file /entry.nu adduser]

    let cases = [
        [argv wants];
        [[bob] [bob]]
        [[bob luca] [bob luca]]
        [[bob --profile luca] [bob luca]]
        [[bob --profile=luca] [bob luca]]
        [[bob "--profile=(touch x)"] [bob "(touch x)"]]
        [[bob --profile] [bob --profile]]
        [[bob --profile luca extra] [bob --profile luca extra]]
        [[bob --profile=luca extra] [bob --profile=luca extra]]
    ]

    let got = $cases | each {|c| with-env {PATH: ($env.PATH | prepend $bin)} { ^$wrapper ...$c.argv | lines } }
    rm --recursive --force $dir

    for c in ($cases | zip $got) {
        assert equal $c.1 ($head ++ $c.0.wants) $"wrapper: adduser-dotfiles ($c.0.argv | str join ' ')"
    }
}

# A root step's error reaches the step's failures and root's crash.json, which the asking run reads, not only stderr.
def step-cases []: nothing -> nothing {
    let dir = mktemp --directory --tmpdir system-apply-step-XXXXXX
    mkdir ($dir | path join runs)
    let failures = $dir | path join FAILURES
    let crash = $dir | path join crash.json

    let step = {|body|
        "" | save --force $failures
        let call = $"use system-apply.nu [step-guarded]; step-guarded install ($failures | to nuon) { ($body) }"
        let env_run = {DOT_RUN_FILE: ($dir | path join runs r.jsonl), DOT_RUN_ID: r, DOT_NO_JOURNAL: 1, DOT_LOG: ERROR}
        let run = with-env $env_run { ^$nu.current-exe --no-config-file -I ($env.FILE_PWD) -c $call | complete }

        {code: $run.exit_code, lines: (open --raw $failures | lines)}
    }

    let crashed = do $step "^sh -c 'echo the cause >&2; exit 4'"
    let raised = try { open $crash } catch { null }

    rm --force $crash
    let made = do $step "error make {msg: 'a raised error'}"
    let made_crash = $crash | path exists
    let clean = do $step "null"

    rm --recursive --force $dir
    assert equal $crashed.code 1 "step: a crashed step's exit code"
    assert (($crashed.lines | length) == 1 and ($crashed.lines.0 =~ "^system layer install: .*exited with code 4")) (
        $"step: a crash's failures line: ($crashed.lines)"
    )
    assert ($raised != null and $raised.command == "system install") $"step: a crash left no root crash.json: ($raised)"
    assert equal $made.lines ["system layer install: a raised error"] "step: an error make's failures line"
    assert (not $made_crash) "step: an error make left a crash.json, it is no crash"
    assert equal $clean {code: 0, lines: []} "step: a clean step wrote a failure"
}

def main [] {
    step-cases
    secrets-cases
    awaited-cases
    exit-cases
    argv-cases
    set-cases
    wrapper-cases
    parse-cases
    resolve-cases
    extra-cases
}
