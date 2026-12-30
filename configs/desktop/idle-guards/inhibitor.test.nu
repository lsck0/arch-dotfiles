#!/usr/bin/env -S nu --no-config-file
# A refused or dead sleep lock is taken again and logged once per streak; logind stubbed, polkit's rule run in node.

use std/assert
use checks.nu [stubs-save]

const SLEEP_GUARD = path self scripts/sleep-guard.nu
const RULES = path self config/49-idle-guards.rules
const LOGGED = "lock was refused or ended"
const WAIT_MAX = 20sec

# one line per call; refused while the file `refuse` is there, else held as long as the command it is given runs
const STUB_INHIBIT = 'echo "$$ $*" >> "$WORLD/inhibits"
[ -e "$WORLD/refuse" ] && { echo "Failed to inhibit: Access denied" >&2; exit 1; }
while [ "${1#--}" != "$1" ]; do shift; done
exec "$@"'
# playing until the file `stopped` is there; an event for each line written to `events`
const STUB_PLAYERCTL = 'case "$*" in
*--follow*) exec tail --lines=+1 --follow "$WORLD/events" ;;
*) [ -e "$WORLD/stopped" ] && echo Stopped || echo Playing ;;
esac'

def await [what: string, ready: closure]: nothing -> nothing {
    assert ($what != "") "await: a wait that times out without saying for what"
    let deadline = (date now) + $WAIT_MAX
    while not (do $ready) {
        assert ((date now) < $deadline) $"($what) not within ($WAIT_MAX)"
        sleep 50ms
    }
}

def taken [world: path]: nothing -> list<string> {
    let calls = open --raw ($world | path join inhibits) | lines
    assert ($calls | all { $in =~ '^\d+ ' }) $"taken: a call without its pid: ($calls)"
    assert ($calls | all { $in =~ "--no-ask-password" }) $"a retried lock would ask for a password: ($calls)"
    $calls
}

def running [world: path]: nothing -> bool {
    let calls = taken $world
    assert ($calls | is-not-empty) "running: no lock was asked for yet"
    let pid = $calls | last | split row " " | first
    assert ($pid != "0") "running: pid 0 is no process"
    $"/proc/($pid)" | path exists
}

# Runs body beside a guard in a world of its own; the guard's stderr.
def guard-run [command: list<string>, body: closure]: nothing -> string {
    assert ($command | is-not-empty) "guard-run: no guard to run"
    assert ([$SLEEP_GUARD $RULES] | all { path exists }) "guard-run: the guard or its rules moved"
    let world = mktemp --directory
    let bin = $world | path join bin
    stubs-save $bin {systemd-inhibit: $STUB_INHIBIT, playerctl: $STUB_PLAYERCTL} --shebang "#!/bin/sh"
    for file in [inhibits events log] { touch ($world | path join $file) }

    let guard = with-env {WORLD: $world, PATH: ($env.PATH | prepend $bin)} {
        job spawn { ^$nu.current-exe --no-config-file ...$command e> ($world | path join log) }
    }
    let failure = try { do $body $world; null } catch {|e| $e.msg }
    let alive = $guard in (job list).id
    try { job kill $guard } catch { }
    let log = open --raw ($world | path join log)
    rm --recursive --force $world
    assert equal $failure null $"the guard, which logged ($log)"
    assert $alive $"the guard died: ($log)"
    $log
}

def event [world: path]: nothing -> nothing {
    let events = $world | path join events
    assert ($events | path exists) "event: the stubbed playerctl follows no file"
    "Playing\n" | save --append $events
}

# Refused at first, then granted, killed while held, and released twice, once with its process gone already.
def retake-case []: nothing -> nothing {
    let log = guard-run [$SLEEP_GUARD media] {|world|
        touch ($world | path join refuse)
        for count in 1..3 {
            event $world
            await $"try ($count)" { (taken $world | length) >= $count and not (running $world) }
            sleep 200ms
        }
        rm ($world | path join refuse)
        event $world
        await "the granted lock" { (taken $world | length) >= 4 and (running $world) }

        let pid = taken $world | last | split row " " | first | into int
        kill $pid
        await "the dead lock" { not (running $world) }
        sleep 200ms
        event $world
        await "the lock taken again" { (taken $world | length) >= 5 and (running $world) }

        touch ($world | path join stopped)
        event $world
        await "the release" { not (running $world) }
        rm ($world | path join stopped)
        event $world
        await "the next hold" { (taken $world | length) >= 6 and (running $world) }
        kill (taken $world | last | split row " " | first | into int)
        touch ($world | path join stopped)
        event $world
        # the guard may see the stop before the death, then it has nothing to say; either way it lives and holds again
        rm ($world | path join stopped)
        event $world
        await "a hold after the late death" { (taken $world | length) >= 7 and (running $world) }
    }
    assert (($log | lines | where $it =~ $LOGGED | length) in [1 2]) $"one line for the streak of refusals, one for the late death: ($log)"
    assert ($log =~ "Access denied") $"the refusal's cause is missing: ($log)"
}

# No event after the first: only the recheck can find the dead lock.
def recheck-case []: nothing -> nothing {
    let script = $"use ($SLEEP_GUARD) guard; guard test test { 0..1 | each {|i| sleep \($i * 60sec\); 'x' } } { true } --recheck 2100ms"
    let log = guard-run [--commands $script] {|world|
        await "the first lock" { (taken $world | is-not-empty) and (running $world) }
        kill (taken $world | last | split row " " | first | into int)
        await "the lock taken again unasked" { (taken $world | length) >= 2 and (running $world) }
    }
    assert equal ($log | lines | where $it =~ $LOGGED | length) 1 $"one dead lock, one line: ($log)"
    assert ($log !~ "Access denied") $"a lock nobody refused was logged as refused: ($log)"
}

# What each wheel and plain user gets from the rules file for an action, null where it leaves polkit's default.
def rule-cases []: nothing -> nothing {
    assert (which node | is-not-empty) "rule-cases: needs node"
    let harness = $"const rules = [], polkit = {Result: {YES: 'yes', AUTH_ADMIN: 'auth_admin'}, addRule: r => rules.push\(r\)};
        ($RULES | open --raw)
        const ask = \(id, wheel\) => rules.map\(r => r\({id}, {isInGroup: g => wheel && g === 'wheel'}\)\).find\(Boolean\) ?? null;
        const ids = ['inhibit-block-sleep', 'inhibit-handle-lid-switch', 'inhibit-block-shutdown', 'inhibit-handle-power-key', 'suspend'];
        console.log\(JSON.stringify\(ids.map\(id => ['org.freedesktop.login1.' + id].flatMap\(id => [ask\(id, true\), ask\(id, false\)]\)\)\)\)"
    let got = $harness | ^node - | from json
    assert equal $got [[yes null] [yes null] [null null] [null null] [null null]] "a lock beyond sleep and lid, or beyond wheel, passes unasked"
}

def main [] {
    assert ($WAIT_MAX > 10sec) "inhibitor.test: a loaded machine rechecks later than that"
    [{ retake-case } { recheck-case } { rule-cases }] | par-each { do $in } | ignore
}
