# The re-exec under interruptible.sh and its state locks; apart since module.nu's `exec` shadows the builtin.

use std/assert
use state.nu [dir-create state-dir]
use proc.nu [succeeds]

const SUPERVISOR = path self interruptible.sh
const LOCK_POLL = 20ms
# $1 where it writes its pid once flock let it in, $2 this nu's pid: a killed run leaves nothing holding the lock
const LOCK_HOLDER = 'echo $$ > "$1.new" && mv "$1.new" "$1" && exec tail --pid="$2" -f /dev/null'

# This process's argv, to re-exec it.
export def self-argv []: nothing -> list<string> {
    let argv = open --raw $"/proc/($nu.pid)/cmdline" | into binary | decode utf-8 | split row (char nul) | drop 1
    assert ($argv | is-not-empty) "self-argv: the kernel shows this process without arguments"
    $argv
}

# Re-execs under interruptible.sh so ctrl+c ends the run; --lock holds a flock that nested runs skip.
export def supervise [--lock: path, --argv: list<string>]: nothing -> nothing {
    let argv = $argv | default (self-argv)
    assert ($argv | is-not-empty) "supervise: nothing to run again"

    if $lock == null {
        if not (is-terminal --stdin) { return }
        if ($env.DOT_INTERRUPTIBLE? | default "") == (^ps -o sid= -p $nu.pid | str trim) { return }
        exec $SUPERVISOR ...$argv
    }

    assert ($lock | str starts-with "/") $"supervise: the lock ($lock) depends on the working directory"
    # DOT_LOCK joins the held locks by it
    assert not ($lock | str contains (char esep)) $"supervise: ($lock) would read as two locks"
    let held = locks-held
    if $lock in $held { return }
    assert ($SUPERVISOR | path exists) $"supervise: no ($SUPERVISOR)"
    dir-create ($lock | path dirname)
    exec $SUPERVISOR --lock $lock env $"DOT_LOCK=($held | append $lock | str join (char esep))" ...$argv
}

# The flocks this process and its parents hold, from DOT_LOCK: a run can hold several, each taken by one re-exec.
export def locks-held []: nothing -> list<string> {
    $env.DOT_LOCK? | default "" | split row (char esep) | where $it != ""
}

# Holds <state dir>/name for the rest of the run, re-execing argv under it; says "dot: <busy>" while waiting.
export def state-lock-hold [name: string, busy: string, --argv: list<string>]: nothing -> nothing {
    assert ($name =~ '^[a-z]+\.lock$') $"state-lock-hold: '($name)' is no lock's name"
    assert ($busy != "") $"state-lock-hold ($name): waits without saying what for"
    let lock = state-dir | path join $name

    if $lock not-in (locks-held) and ($lock | path exists) and not (succeeds flock --nonblock $lock true) {
        print --stderr $"dot: ($busy), waiting for it"
    }

    supervise --lock $lock --argv=$argv
    assert ($lock in (locks-held)) $"state-lock-hold: the run goes on without ($lock)"
}

# Runs body holding <state dir>/name, released after it, for a part of a run too short to keep others out of the whole;
# what body starts finds the lock in DOT_LOCK.
export def state-lock-during [name: string, busy: string, body: closure]: nothing -> any {
    assert ($name =~ '^[a-z]+\.lock$') $"state-lock-during: '($name)' is no lock's name"
    assert ($busy != "") $"state-lock-during ($name): waits without saying what for"
    let lock = state-dir | path join $name
    let held = locks-held
    if $lock in $held { return (do $body) }
    dir-create ($lock | path dirname)
    if ($lock | path exists) and not (succeeds flock --nonblock $lock true) { print --stderr $"dot: ($busy), waiting for it" }

    let ready = mktemp --dry --tmpdir dot-lock-XXXXXX
    let run_pid = $nu.pid
    # --no-fork: the holder is flock's own process, a kill of its pid lets go
    let holder = job spawn { ^flock --no-fork $lock sh -c $LOCK_HOLDER holder $ready $run_pid | complete }

    while not ($ready | path exists) {
        if $holder not-in (job list | get id) { error make {msg: $"($lock): flock ended without the lock"} }
        sleep $LOCK_POLL
    }

    let pid = open --raw $ready | str trim
    rm --force $ready
    assert ($pid =~ '^[1-9][0-9]*$') $"state-lock-during ($name): the holder wrote no pid: ($pid | to nuon)"

    try { with-env {DOT_LOCK: ($held | append $lock | str join (char esep))} { do $body } } finally { ^kill -KILL $pid }
}

# Holds run.lock, the user layer's, for the rest of the run; dot.nu takes it before the pipeline parse.
export def user-locked [--argv: list<string>]: nothing -> nothing {
    assert ($argv == null or ($argv | is-not-empty)) "user-locked: an empty command to run again"
    state-lock-hold run.lock "another dot run holds the user layer" --argv=$argv
    assert (state-dir | path join run.lock | $in in (locks-held)) "user-locked: the run goes on without run.lock"
}
