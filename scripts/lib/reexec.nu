# The re-exec under interruptible.sh and its state locks; apart since module.nu's `exec` shadows the builtin.

use std/assert
use state.nu [dir-create state-dir]
use proc.nu [succeeds]

const SUPERVISOR = path self interruptible.sh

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

# Holds run.lock, the user layer's, for the rest of the run; dot.nu takes it before the pipeline parse.
export def user-locked [--argv: list<string>]: nothing -> nothing {
    assert ($argv == null or ($argv | is-not-empty)) "user-locked: an empty command to run again"
    state-lock-hold run.lock "another dot run holds the user layer" --argv=$argv
    assert (state-dir | path join run.lock | $in in (locks-held)) "user-locked: the run goes on without run.lock"
}
