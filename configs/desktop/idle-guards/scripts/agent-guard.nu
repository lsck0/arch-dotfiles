#!/usr/bin/env -S nu --no-config-file --stdin
# keeps the machine awake while a coding agent has a turn or subagent in flight; called from the agents' hooks

use std/assert

const POLL = 5sec
const SESSION_DEFAULT = "default"
const SHELLS = [sh bash dash zsh]
const INHIBIT_SLEEP = "sleep"
const INHIBIT_LID = "handle-lid-switch"
const BATTERY_DISCHARGING = "Discharging"
# logind drops an inhibitor when its process is gone, a moment after the kill
const RELEASE_SETTLE = 500ms
# every start hook, tool calls included, rewrites the claim; an older claim's turn or subagent count lost its stop hook
# (a turn interrupted with ESC fires none) and would hold up for good, so it stops counting past this
const CLAIM_TTL = 30min

def state-dir []: nothing -> path {
    let dir = $env.XDG_RUNTIME_DIR? | default $"/run/user/(^id -u | str trim)" | path join agent-busy
    mkdir $dir
    assert equal ($dir | path type) dir $"agent-guard: ($dir) is no directory"
    $dir
}

def stat-fields [pid: string]: nothing -> list<string> {
    assert ($pid =~ '^\d+$') $"agent-guard: ($pid) is no pid"
    let fields = open --raw $"/proc/($pid)/stat" | str replace --regex '^.*\) ' '' | split row " "
    assert ($fields.0 =~ '^[A-Za-z]$') $"agent-guard: the state of ($pid) reads ($fields.0), so the comm was cut wrong"
    assert (($fields | length) > 19) $"agent-guard: no start time in the ($fields | length) fields of ($pid)"
    $fields
}

# A process claim, "<pid> <start time>": a pid alone outlives its process once the kernel reuses it.
export def claim-of [pid: string]: nothing -> string {
    let started = stat-fields $pid | get 19
    assert ($started =~ '^\d+$') $"agent-guard: ($pid) started at ($started), no count of ticks"
    $"($pid) ($started)"
}

def alive [claim: string]: nothing -> bool {
    assert equal $claim ($claim | str trim) "agent-guard: an untrimmed claim never matches its process"
    let pid = $claim | split row " " | first
    $pid != "" and (try { (claim-of $pid) == $claim } catch { false })
}

# Empty reads as missing too: a hook's `save --force` truncates the file before it writes.
def read-or [file: path, fallback: string]: nothing -> string {
    assert equal $fallback ($fallback | str trim) $"agent-guard: ($file) falls back to an untrimmed text"
    assert ($file | str starts-with "/") $"agent-guard: ($file) depends on the hook's directory"
    let text = if ($file | path exists) { open --raw $file | str trim } else { "" }
    if $text == "" { $fallback } else { $text }
}

def session-id []: string -> string {
    let payload = $in
    let sid = try { $payload | from json | get session_id } catch { $SESSION_DEFAULT } | default $SESSION_DEFAULT

    # the id becomes a state-file name; a '/' would escape the state dir, so reject it
    let name = if ($sid | str contains "/") { $SESSION_DEFAULT } else { $sid }
    assert equal ($name | path basename) $name $"agent-guard: ($name) is more than a file name"
    $name
}

def ppid-of [pid: string]: nothing -> string {
    let parent = stat-fields $pid | get 1
    assert ($parent =~ '^\d+$') $"agent-guard: the parent of ($pid) reads ($parent)"
    assert ($parent != $pid) $"agent-guard: ($pid) is its own parent"
    $parent
}

# The agent process, whose exit ends the claim: past any shell a `bash -c` left between it and the hook.
def parent-pid []: nothing -> string {
    # comm is cut at 15 bytes, a longer name never matches
    assert ($SHELLS | all { ($in | str length) <= 15 }) $"agent-guard: a shell name longer than a comm: ($SHELLS)"
    mut pid = ppid-of ($nu.pid | into string)

    while $pid != "1" and (open --raw $"/proc/($pid)/comm" | str trim) in $SHELLS { $pid = ppid-of $pid }

    assert ($pid != ($nu.pid | into string)) "agent-guard: the claim names the hook, which ends at once"
    $pid
}

export def session-busy [dir: path, sid: string]: nothing -> bool {
    let pid_file = $dir | path join $"($sid).pid"
    let turn_file = $dir | path join $"($sid).turn"
    let agents_file = $dir | path join $"($sid).agents"
    assert equal ($pid_file | path dirname) $dir $"agent-guard: session ($sid) leads out of ($dir)"
    # the start hooks touch the claim, the holder only polls it
    assert ($CLAIM_TTL > $POLL) $"agent-guard: a claim expires in ($CLAIM_TTL), before the next look"
    let claim = read-or $pid_file ""

    if not (alive $claim) {
        # a dead session's turn or subagent count would come back with its claim
        if (read-or $pid_file "") == $claim { rm --force $pid_file $turn_file $agents_file }
        return false
    }

    assert ($claim != "") $"agent-guard: session ($sid) lives without a claim"
    if ((date now) - (ls $pid_file).0.modified) > $CLAIM_TTL { rm --force $turn_file $agents_file }

    let agents = read-or $agents_file "0" | into int
    assert ($agents >= 0) $"agent-guard: session ($sid) counts ($agents) subagents"
    ($turn_file | path exists) or $agents > 0
}

def any-busy [dir: path]: nothing -> bool {
    assert equal ($dir | path type) dir $"agent-guard: no state dir ($dir), every session reads as idle"
    glob ($dir | path join "*.pid") | any {|f| session-busy $dir ($f | path parse | get stem) }
}

def on-battery []: nothing -> bool {
    # the kernel's list; a word off it would read as mains for good
    assert ($BATTERY_DISCHARGING in [Unknown Charging Discharging "Not charging" Full]) $"agent-guard: no battery reads ($BATTERY_DISCHARGING)"
    glob /sys/class/power_supply/BAT*/status | any { (open --raw $in | str trim) == $BATTERY_DISCHARGING }
}

def lid-closed []: nothing -> bool {
    glob /proc/acpi/button/lid/*/state | any { open --raw $in | str contains closed }
}

def docked []: nothing -> bool {
    (^busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager Docked | complete).stdout
        | str contains "true"
}

def power-read []: nothing -> record<on_battery: bool, lid_closed: bool, docked: bool> {
    let on_battery = on-battery
    let lid_closed = $on_battery and (lid-closed)

    let power = {on_battery: $on_battery, lid_closed: $lid_closed, docked: ($lid_closed and (docked))}
    assert ($power.on_battery or not $power.lid_closed) "agent-guard: the lid counts on mains"
    assert ($power.lid_closed or not $power.docked) "agent-guard: docked with an open lid"
    $power
}

# The inhibitors a working agent holds: none for a closed, undocked notebook on battery, so it suspends.
export def inhibits-wanted [power: record<on_battery: bool, lid_closed: bool, docked: bool>]: nothing -> list<string> {
    assert ($power.lid_closed or not $power.docked) $"agent-guard: docked is read behind a closed lid only: ($power | to nuon)"
    let wanted = if not $power.on_battery {
        [$INHIBIT_SLEEP $INHIBIT_LID]
    } else if $power.lid_closed and not $power.docked {
        []
    } else {
        [$INHIBIT_SLEEP]
    }

    assert ($INHIBIT_LID not-in $wanted or not $power.on_battery) "agent-guard: a notebook in a bag would stay awake"
    assert ($INHIBIT_LID not-in $wanted or $INHIBIT_SLEEP in $wanted) "agent-guard: the lid held and sleep not"
    assert ($power.on_battery or ($wanted | length) == 2) $"agent-guard: on mains only ($wanted) held"
    assert ($power.lid_closed or $wanted != []) "agent-guard: an open notebook would sleep under its agents"
    assert equal ($wanted | uniq) $wanted $"agent-guard: one inhibitor wanted twice: ($wanted)"
    $wanted
}

# An inhibitor that ends with the holder, so a killed holder never leaks it.
def inhibit-spawn [what: string]: nothing -> int {
    # systemd-inhibit takes a list joined by colons; here each lock is released on its own
    assert ($what !~ ":") $"agent-guard: ($what) are several locks in one"
    assert ($what in [$INHIBIT_SLEEP $INHIBIT_LID]) $"agent-guard: nothing here releases ($what)"
    let holder = $nu.pid
    let job = job spawn {
        (^systemd-inhibit $"--what=($what)" --who="coding agent" --why="agent working" --mode=block
            tail $"--pid=($holder)" --follow /dev/null)
    }
    assert ($job > 0) $"agent-guard: ($what) held by the main thread's own id"
    $job
}

# One holder for all agents; it exits by itself once nothing is busy.
def holder-ensure [dir: path]: nothing -> nothing {
    assert equal ($env.CURRENT_FILE | path basename) agent-guard.nu "agent-guard: the holder would run another script"
    assert equal ($env.CURRENT_FILE | path type) file $"agent-guard: ($env.CURRENT_FILE) is gone, nothing would hold"
    assert ((ls --long $env.CURRENT_FILE).0.mode =~ '^r.x') $"agent-guard: setsid cannot run ($env.CURRENT_FILE)"
    if (alive (read-or ($dir | path join .holder) "")) { return }
    ^setsid --fork $env.CURRENT_FILE hold out+err> /dev/null
}

# Parallel subagent hooks would lose counts in an unlocked read-modify-write.
def agents-add [dir: path, sid: string, delta: int]: nothing -> nothing {
    let lock = $dir | path join .agents.lock
    assert ($delta in [-1 1]) $"agent-guard: one hook moves the count by ($delta)"
    assert ($lock != ($dir | path join $"($sid).agents")) "agent-guard: the lock is the count itself, which save truncates"
    assert equal ($env.CURRENT_FILE | path basename) agent-guard.nu "agent-guard: agents-add-locked is this script's own verb"
    ^flock $lock $nu.current-exe --no-config-file $env.CURRENT_FILE agents-add-locked $sid $"($delta)"
}

def start [stdin: string, subagent: bool]: nothing -> nothing {
    let dir = state-dir
    let sid = $stdin | session-id
    let pid_file = $dir | path join $"($sid).pid"
    assert equal ($pid_file | path dirname) $dir $"agent-guard: the claim of ($sid) lands outside ($dir)"
    let claim = claim-of (parent-pid)
    assert equal ($claim | split row " " | length) 2 $"agent-guard: ($claim) is no pid and start time"
    $claim | save --force $pid_file
    if $subagent { agents-add $dir $sid 1 } else { touch ($dir | path join $"($sid).turn") }

    holder-ensure $dir
}

def "main turn-start" []: string -> nothing { start $in false }
def "main subagent-start" []: string -> nothing { start $in true }
def "main turn-end" []: string -> nothing {
    let sid = $in | session-id
    let dir = state-dir
    let turn_file = $dir | path join $"($sid).turn"
    assert equal ($turn_file | path dirname) $dir $"agent-guard: ending the turn of ($sid) removes a file outside ($dir)"
    # rm --force is as quiet about the wrong file as about none
    assert (($turn_file | path type) in [null file]) $"agent-guard: ($turn_file) is no turn"
    rm --force $turn_file
}

def "main subagent-stop" []: string -> nothing {
    let sid = $in | session-id
    agents-add (state-dir) $sid (-1)
}

# Exits 0 while an agent works and may keep the machine up (hypridle's condition).
def "main busy" []: nothing -> nothing {
    if not (any-busy (state-dir)) or (inhibits-wanted (power-read) | is-empty) { exit 1 }
}

def "main agents-add-locked" [sid: string, delta: int]: nothing -> nothing {
    assert ($delta in [-1 1]) $"agent-guard: agents-add-locked by ($delta), a hook is one subagent"
    let dir = state-dir
    let file = $dir | path join $"($sid).agents"
    assert equal ($file | path dirname) $dir $"agent-guard: the count of ($sid) lands outside ($dir)"
    let before = read-or $file "0" | into int
    assert ($before >= 0) $"agent-guard: ($file) held ($before)"
    let after = [($before + $delta) 0] | math max
    assert (($after - $before | math abs) <= 1) $"agent-guard: ($file) went from ($before) to ($after)"
    assert ($delta < 0 or $after > 0) $"agent-guard: a started subagent left ($file) at ($after)"
    $after | into string | save --force $file
}

def "main hold" []: nothing -> nothing {
    let dir = state-dir
    let holder_file = $dir | path join .holder
    # all of these before the first lock: a holder that dies drops every lock it has
    assert (not ($holder_file | str ends-with ".pid")) "agent-guard: the holder counts itself as a session"
    assert ($RELEASE_SETTLE < $POLL) $"agent-guard: a release settles in ($RELEASE_SETTLE), longer than a poll"
    assert ($INHIBIT_SLEEP != $INHIBIT_LID) "agent-guard: one name for both locks"
    let claim = claim-of ($nu.pid | into string)
    assert (alive $claim) $"agent-guard: the holder's own claim ($claim) reads as dead, each hook would start one more"
    $claim | save --force $holder_file

    mut held = {}
    loop {
        while (any-busy $dir) {
            let wanted = inhibits-wanted (power-read)
            let before = $held

            for what in ($before | columns | where $it not-in $wanted) {
                let job = $before | get $what
                job kill $job
                assert ($job not-in (job list).id) $"agent-guard: ($what) released, its inhibitor ($job) runs on"
                $held = $held | reject $what
            }

            for what in ($wanted | where $it not-in ($before | columns)) { $held = $held | insert $what (inhibit-spawn $what) }
            assert equal ($held | columns | sort) ($wanted | sort) "agent-guard: held and wanted differ"
            assert equal ($held | values | uniq | length) ($held | columns | length) "agent-guard: two locks in one job"

            # lid closed on mains, then the charger pulled: logind handled the lid long ago, so suspend here
            if $INHIBIT_LID in $before and ($wanted | is-empty) {
                assert equal $held {} "agent-guard: suspending against an own lock"
                sleep $RELEASE_SETTLE
                # refused only while another guard's inhibitor holds sleep, which keeps the machine up on purpose
                ^systemctl suspend | complete | ignore
            }

            sleep $POLL
        }

        # a start hook landing after the last check sees the claim gone and spawns its own holder
        if (read-or $holder_file "") == $claim { rm --force $holder_file }
        assert ((read-or $holder_file "") != $claim) "agent-guard: a holder on its way out still claims to hold"
        if not (any-busy $dir) or ($holder_file | path exists) { break }
        $claim | save --force $holder_file
    }
}

def main []: nothing -> nothing {
    print --stderr "usage: agent-guard turn-start|turn-end|subagent-start|subagent-stop|busy"
    exit 2
}
