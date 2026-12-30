#!/usr/bin/env -S nu --no-config-file
# The apply runs under the flock with DOT_LOCK naming it; a run already holding the lock goes on without a re-exec.
use proc.nu [succeeds wait-until]
use std/assert

const SUPERVISOR = path self interruptible.sh
const STEP_WAIT = 20sec

# A shell that prints DOT_LOCK and whether the lock is free to a third process.
def probe [lock: path]: nothing -> list<string> {
    assert ($lock !~ "'") $"probe: a quote ends the lock's in sh: ($lock)"
    [sh -c $"echo \"$DOT_LOCK\"; if flock --nonblock '($lock)' true; then echo free; else echo held; fi"]
}

def hold [state: path, argv: list<string>, --held: string]: nothing -> record {
    assert ($argv | is-not-empty) "hold: nothing to run under the lock"
    let call = $"use reexec.nu [user-locked]; user-locked --argv ($argv | to nuon); print returned"
    let env_extra = {XDG_STATE_HOME: $state} | merge (if $held != null { {DOT_LOCK: $held} } else { {} })
    with-env $env_extra { "" | ^$nu.current-exe --no-config-file -I ($env.FILE_PWD) -c $call | complete }
}

def lock-cases [dir: path]: nothing -> nothing {
    let state = $dir | path join state
    let lock = $state | path join dotfiles run.lock
    let run = hold $state (probe $lock)

    assert equal $run.exit_code 0 $run.stderr
    assert equal ($run.stdout | lines) [$lock held] "the argv did not run under run.lock with DOT_LOCK naming it"
    let nested = hold $state (probe $lock) --held $lock
    assert equal $nested.exit_code 0 $nested.stderr
    assert equal ($nested.stdout | lines) [returned] "a run already holding run.lock re-execed under it again"
}

# A lock held for a part of a run: theirs while body runs, free after it, also when body fails or the run is killed.
def during-cases [dir: path]: nothing -> nothing {
    let state = $dir | path join during
    let lock = $state | path join dotfiles part.lock
    let inside = $dir | path join inside
    let call = {|body| with-env {XDG_STATE_HOME: $state} {
        ^$nu.current-exe --no-config-file -I ($env.FILE_PWD) -c $"use reexec.nu [state-lock-during]; ($body)" | complete
    } }
    let part = {|body| $"state-lock-during part.lock busy { ($body) }" }
    let argv = probe $lock
    let run = do $call ([
        (do $part $"^($argv.0) -c ($argv.2 | to nuon)") (do $part (do $part "print nested")) $"try { (do $part 'error make {msg: x}') }"
    ] | str join "; ")

    assert equal $run.exit_code 0 $run.stderr
    assert equal ($run.stdout | lines) [$lock held nested] "the body did not run once under the lock, or a nested one waited"
    assert (succeeds flock --nonblock $lock true) "the lock outlived its body"

    let killed = job spawn { do $call $"$nu.pid | save ($inside | to nuon); (do $part $'touch ($inside).held; sleep 300sec')" }
    let started = wait-until $STEP_WAIT 50ms { $"($inside).held" | path exists }
    let pid = open --raw $inside | str trim
    assert ($pid =~ '^[1-9]\d+$') $"the run wrote no pid: ($pid | to nuon)"
    let held = not (succeeds flock --nonblock $lock true)
    ^kill -KILL $pid
    assert ($started and $held) "the killed run never held the lock, so it tests nothing"
    # tail looks for its pid once a second
    assert (wait-until $STEP_WAIT 50ms { succeeds flock --nonblock $lock true }) "a killed run left the lock held"
}

# A closed terminal hangs up the run's whole group; a step in a session of its own (log.nu's) has to end with it.
def hangup-cases [dir: path]: nothing -> nothing {
    let step = $dir | path join step
    let code = $dir | path join code
    let run = $"setsid sh -c 'echo $$ > ($step); exec sleep 300' & wait"
    let group = (^bash -c 'setsid bash -c '"'"'"$@"; echo $? > "$0"'"'"' "$0" "$@" > /dev/null 2>&1 < /dev/null & echo $!'
        $code env $"TMPDIR=($dir)" $SUPERVISOR --lock ($dir | path join hangup.lock) bash -c $run | str trim)

    # both go to kill, where an empty or zero one means another group
    assert ($group =~ '^[1-9]\d+$') $"no process group to hang up: ($group | to nuon)"
    let started = wait-until $STEP_WAIT 50ms { ($step | path exists) and (open --raw $step | str trim) != "" }
    assert $started "the supervised step never started"
    let pid = open --raw $step | str trim
    assert ($pid =~ '^[1-9]\d+$') $"the step wrote no pid: ($pid | to nuon)"
    ^bash -c 'kill -HUP -- "-$1"' kill $group
    let ended = wait-until $STEP_WAIT 50ms { not (succeeds kill -0 $pid) }
    if not $ended { ^kill -KILL $pid }
    assert $ended "a step in its own session outlived the closed terminal"
}

def main [] {
    let dir = mktemp --directory --tmpdir dot-reexec-test-XXXXXX

    try { lock-cases $dir; during-cases $dir; hangup-cases $dir } catch {|e|
        rm --recursive --force $dir
        error make $e
    }

    rm --recursive --force $dir
}
