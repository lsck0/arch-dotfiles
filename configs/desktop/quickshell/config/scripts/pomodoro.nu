#!/usr/bin/env -S nu --no-config-file

const HERE = path self | path expand | path dirname
use std/assert
use ($HERE | path join lib shell.nu) [SHELL_CONFIG action-notify epoch-now epoch-to-calendar json-save-atomic sounds-on]

const CONFIG_PATH = ($SHELL_CONFIG | path join pomodoro.json)
const CONFIG_DEFAULT = {focus: 25, break: 5, long: 15, cycles: 4}
const DOT = ($nu.home-dir | path join .local bin dot)
const UNIT_PREFIX = "quickshell-pomodoro"
const GLYPH = "\u{f051f}"
const STATE_KEYS = [running paused phase endsAt cycle remaining work break long cycles]
# what runs under the lock, `main locked <verb>`; _elapsed is the timer's
const LOCKED_VERBS = [start stop pause resume toggle skip retime]
const PHASE_LABELS = {work: "Focus", break: "Break", long: "Long break"}
const CHIME = ($SHELL_CONFIG | path join sounds pomodoro.oga)
const CHIME_VOLUME = 0.3
const CHIME_TIMEOUT = "3s"

def config-load []: nothing -> record {
    let config = $CONFIG_DEFAULT | merge (try { open $CONFIG_PATH } catch { {} })
    assert ($CONFIG_DEFAULT | columns | all {|key| ($config | get $key | describe) == int }) $"config-load: a length is no whole number: ($config)"
    assert ($config.focus > 0) $"config-load: focus of ($config.focus)m"
    assert ($config.break > 0) $"config-load: break of ($config.break)m"
    assert ($config.long > 0) $"config-load: long break of ($config.long)m"
    assert ($config.cycles > 0) $"config-load: a long break every ($config.cycles) blocks"
    $config
}

# the config's lengths under the state's phase names
def lengths-of [config: record]: nothing -> record {
    let lengths = {work: $config.focus, break: $config.break, long: $config.long, cycles: $config.cycles}
    assert (($PHASE_LABELS | columns) ++ [cycles] == ($lengths | columns)) $"lengths-of: a phase without a length: ($lengths)"
    $lengths
}

# In the bare runtime dir, which exists from login: the shell's watch on a file under a missing dir never fires.
def state-path []: nothing -> path {
    assert (($env.XDG_RUNTIME_DIR | path type) == dir) $"state-path: no runtime dir ($env.XDG_RUNTIME_DIR)"
    $env.XDG_RUNTIME_DIR | path join quickshell-pomodoro.json
}

def lock-path []: nothing -> path { $env.XDG_RUNTIME_DIR | path join quickshell-pomodoro.lock }

# state-save and timer-arm as one unit: two rapid "set" calls would leave endsAt and the armed timer disagreeing
def with-lock [...rest: string]: nothing -> nothing {
    assert (($rest | length) == 1) $"with-lock: want one verb, got ($rest | to nuon)"
    assert ($rest.0 in $LOCKED_VERBS) $"with-lock: no locked verb ($rest.0)"
    assert ((lock-path) != (state-path)) "with-lock: saving the state would rename over the lock"
    assert ($env.CURRENT_FILE | path exists) $"with-lock: ($env.CURRENT_FILE) cannot call itself"
    ^flock (lock-path) $nu.current-exe --no-config-file ($env.CURRENT_FILE | path expand) locked ...$rest
}

def state-load []: nothing -> record {
    if not (state-path | path exists) { return {running: false, paused: false} }

    let state = open (state-path)
    assert $state.running "state-load: a stop removes the state, a kept one runs"
    assert ($state.phase in $PHASE_LABELS) $"state-load: phase ($state.phase)"
    assert ($state.paused or $state.endsAt > 0) $"state-load: ($state.phase) runs without an end"
    assert ($state.cycle >= 1) $"state-load: pomodoro ($state.cycle)"
    assert ($state.remaining >= 0) $"state-load: ($state.remaining)s left"
    let lengths = $PHASE_LABELS | columns | each {|phase| $state | get --optional $phase | default 0 }
    assert ($lengths | all { $in > 0 }) $"state-load: a phase without a length: ($lengths)"
    $state
}

def state-save [state: record]: nothing -> nothing {
    let kept = $state | select --optional ...$STATE_KEYS
    assert $kept.running "state-save: a stopped timer has no state"
    assert ($kept | values | all { $in != null }) $"state-save: incomplete: ($kept | to nuon)"
    assert ($kept.phase in $PHASE_LABELS) $"state-save: phase ($kept.phase)"
    assert ($kept.cycle >= 1) $"state-save: pomodoro ($kept.cycle)"
    assert ($kept.remaining >= 0) $"state-save: ($kept.remaining)s left"
    assert ($kept.paused == ($kept.endsAt == 0)) $"state-save: paused ($kept.paused) with an end at ($kept.endsAt)"
    json-save-atomic $kept (state-path)
    assert ((open (state-path)) == $kept) $"state-save: read back differently from ($kept | to nuon)"
}

# Plays in the foreground: the timer's unit kills background children on exit.
def chime-play []: nothing -> nothing {
    assert ($CHIME_VOLUME > 0.0) "chime-play: a silent chime"
    assert ($CHIME_VOLUME <= 1.0) $"chime-play: volume ($CHIME_VOLUME) clips"
    if ($CHIME | path exists) and (sounds-on) {
        ^timeout $CHIME_TIMEOUT pw-play --media-role Notification --volume $CHIME_VOLUME $CHIME | complete | ignore
    }
}

def clock [seconds: int]: nothing -> string {
    assert ($seconds >= 0) $"clock: ($seconds)s left"
    let text = $"($seconds // 60):($seconds mod 60 | fill -a r -c 0 -w 2)"
    assert ($text =~ '^\d+:[0-5]\d$') $"clock: ($seconds)s reads ($text)"
    $text
}

def timer-cancel []: nothing -> nothing {
    let timers = ^systemctl --user list-timers --all --output=json $"($UNIT_PREFIX)-*.timer" | from json | get unit
    assert ($timers | all { str starts-with $UNIT_PREFIX }) $"timer-cancel: would stop another's unit: ($timers | to nuon)"
    # the service of an elapsed timer runs this very script
    assert ($timers | all { str ends-with ".timer" }) $"timer-cancel: would stop itself: ($timers | to nuon)"
    if ($timers | is-not-empty) { ^systemctl --user stop ...$timers }
}

# Wall-clock like endsAt: a monotonic timer pauses in suspend and leaves the card at 00:00.
def timer-arm [ends_at: int]: nothing -> nothing {
    assert ($ends_at > 0) $"timer-arm: ends at ($ends_at)"
    assert ($env.CURRENT_FILE | path exists) $"timer-arm: the timer would call a missing ($env.CURRENT_FILE)"
    timer-cancel
    (^systemd-run --user --quiet --collect $"--on-calendar=(epoch-to-calendar $ends_at)" --timer-property=AccuracySec=1s
        $"--unit=($UNIT_PREFIX)-(date now | into int)" flock (lock-path) $nu.current-exe --no-config-file
        ($env.CURRENT_FILE | path expand) locked _elapsed)
}

def phase-start [state: record, phase: string, seconds: int]: nothing -> nothing {
    assert ($phase in $PHASE_LABELS) $"phase-start: phase ($phase)"
    assert ($seconds > 0) $"phase-start: ($phase) for ($seconds)s"
    assert (($state | get $phase) > 0) $"phase-start: ($phase) has no length"
    assert ($state.cycle >= 1) $"phase-start: pomodoro ($state.cycle)"
    let ends_at = (epoch-now) + $seconds
    state-save ($state | merge {running: true, paused: false, phase: $phase, endsAt: $ends_at, remaining: 0})
    timer-arm $ends_at
}

def phase-advance [--chime]: nothing -> nothing {
    let state = state-load

    if not $state.running { return }

    let config = config-load
    let lengths = lengths-of $config

    if $state.phase == work {
        let next = if $state.cycle mod $config.cycles == 0 { "long" } else { "break" }
        let minutes = $lengths | get $next
        phase-start ($state | merge $lengths) $next ($minutes * 60)
        action-notify $GLYPH "Focus block done" $"($PHASE_LABELS | get $next) for ($minutes)m" --urgency normal
    } else {
        let cycle = $state.cycle + 1
        phase-start ($state | merge $lengths | merge {cycle: $cycle}) work ($config.focus * 60)
        action-notify $GLYPH "Break over" $"Focus for ($config.focus)m, pomodoro ($cycle)" --urgency normal
    }

    let after = state-load
    let finished = if $state.phase == work { 0 } else { 1 }
    assert ($after.phase != $state.phase) $"phase-advance: still in ($state.phase)"
    assert ($after.cycle == $state.cycle + $finished) $"phase-advance: pomodoro ($state.cycle) became ($after.cycle)"
    assert (not $after.paused) $"phase-advance: ($after.phase) starts paused"
    if $chime { chime-play }
}

# a running timer takes the new lengths: the current phase keeps its elapsed time against its new length
def "main locked retime" []: nothing -> nothing {
    let state = state-load

    if not $state.running { return }

    let config = config-load
    let lengths = lengths-of $config

    let total = ($state | get $state.phase) * 60
    assert ($total > 0) $"retime: ($state.phase) of ($total)s"
    let left = if $state.paused { $state.remaining } else { [($state.endsAt - (epoch-now)) 0] | math max }
    let left = ($lengths | get $state.phase) * 60 - ($total - $left)
    let state = $state | merge $lengths

    if $left <= 0 {
        state-save $state
        phase-advance
    } else if $state.paused {
        state-save ($state | merge {remaining: $left})
    } else {
        phase-start $state $state.phase $left
    }

    let after = state-load
    assert ($after.cycles == $config.cycles) $"retime: a long break every ($after.cycles), want ($config.cycles)"
    assert ($left <= 0 or $after.phase == $state.phase) $"retime: ($state.phase) became ($after.phase) with ($left)s left"
    assert ($left <= 0 or $after.paused == $state.paused) $"retime: paused ($state.paused) became ($after.paused)"
}

def "main start" []: nothing -> nothing { with-lock start }
def "main stop" []: nothing -> nothing { with-lock stop }
def "main pause" []: nothing -> nothing { with-lock pause }
def "main resume" []: nothing -> nothing { with-lock resume }
def "main toggle" []: nothing -> nothing { with-lock toggle }
def "main skip" []: nothing -> nothing { with-lock skip }

# set <key> <value> ...: focus, break, long (minutes) or cycles, stored as the module's options
def "main set" [...pairs: string]: nothing -> nothing {
    # the option behind each key, written by mod.nu beside the lengths
    let options = config-load | get --optional options
    if $options == null { error make {msg: $"($CONFIG_PATH) names no options: dot apply desktop/quickshell"} }
    assert (($options | columns | sort) == ($CONFIG_DEFAULT | columns | sort)) $"set: the options are ($options), want one per length"
    assert ($options | values | all { str starts-with "pomodoro_" }) $"set: an option of something else: ($options)"
    let keys = $options | columns | str join ' '
    if ($pairs | is-empty) or ($pairs | length) mod 2 != 0 { error make {msg: $"want <key> <value> pairs, keys: ($keys)"} }

    for pair in ($pairs | chunks 2) {
        let option = $options | get --optional $pair.0
        if $option == null { error make {msg: $"($pair.0): want one of ($keys)"} }

        let saved = ^$DOT set $"desktop/quickshell.($option)" $pair.1 --no-system | complete
        if $saved.exit_code != 0 {
            action-notify $GLYPH "Pomodoro" $"Could not save ($pair.0): ($saved.stderr | str trim | lines | last 1 | str join)"
            exit 1
        }
    }

    with-lock retime
}

def "main status" [--json (-j)]: nothing -> nothing {
    let state = state-load
    let config = config-load

    let status = if not $state.running {
        {
            running: false, paused: false, phase: idle, label: Pomodoro, remainingSeconds: 0, remaining: "", cycle: 0,
            totalSeconds: 0, defaultWork: $config.focus, longEvery: $config.cycles, tooltip: "Pomodoro: off"
        }
    } else {
        let remaining = [(if $state.paused { $state.remaining } else { $state.endsAt - (epoch-now) }) 0] | math max
        let label = $PHASE_LABELS | get $state.phase
        let paused_note = if $state.paused { " (paused)" } else { "" }

        {
            running: true, paused: $state.paused, phase: $state.phase, label: $label, remainingSeconds: $remaining,
            remaining: (clock $remaining), cycle: $state.cycle,
            totalSeconds: (($state | get $state.phase) * 60),
            longEvery: ($state.cycles? | default $config.cycles),
            tooltip: $"($label) :: (clock $remaining) left :: pomodoro ($state.cycle)($paused_note)"
        }
    }

    assert ($status.running == ($status.totalSeconds > 0)) $"status: running ($status.running), ($status.totalSeconds)s in all"
    assert ($status.longEvery > 0) $"status: a long break every ($status.longEvery)"
    assert (($status.tooltip | lines | length) == 1) $"status: the tooltip is one line: ($status.tooltip)"
    print (if $json { $status | to json -r } else { $status.tooltip })
}

# the lengths in minutes and the focus blocks before a long break, as json
def "main config" []: nothing -> nothing { print (config-load | to json -r) }

def main []: nothing -> nothing { main status }

# reached only through with-lock's flock-wrapped re-invocation: the actual state mutations
def "main locked start" []: nothing -> nothing {
    let config = config-load
    phase-start ({cycle: 1} | merge (lengths-of $config)) work ($config.focus * 60)
    action-notify $GLYPH $"Focus for ($config.focus)m" "Pomodoro 1 started"
    let state = state-load
    assert ($state.phase == work) $"start: began with ($state.phase)"
    assert ($state.cycle == 1) $"start: began at pomodoro ($state.cycle)"
    assert ($state.endsAt <= (epoch-now) + $config.focus * 60) $"start: ends at ($state.endsAt), past one focus block"
}

def "main locked stop" []: nothing -> nothing {
    timer-cancel
    rm -f (state-path)
    action-notify $GLYPH "Pomodoro stopped"
    assert (not (state-load).running) "stop: still running"
}

def "main locked pause" []: nothing -> nothing {
    let state = state-load

    if not $state.running or $state.paused { return }

    let remaining = [($state.endsAt - (epoch-now)) 0] | math max
    timer-cancel
    state-save ($state | merge {paused: true, endsAt: 0, remaining: $remaining})

    action-notify $GLYPH "Pomodoro paused" $"(clock $remaining) left"
    let after = state-load
    assert $after.paused "pause: still running"
    assert ($after.phase == $state.phase) $"pause: ($state.phase) became ($after.phase)"
}

def "main locked resume" []: nothing -> nothing {
    let state = state-load

    if not $state.paused { return }

    let remaining = if $state.remaining > 0 { $state.remaining } else { 60 }
    phase-start $state $state.phase $remaining
    action-notify $GLYPH "Pomodoro resumed" $"(clock $remaining) left"
    let after = state-load
    assert (not $after.paused) "resume: still paused"
    assert ($after.phase == $state.phase) $"resume: ($state.phase) became ($after.phase)"
}

def "main locked toggle" []: nothing -> nothing {
    let state = state-load
    if not $state.running { main locked start } else if $state.paused { main locked resume } else { main locked pause }
    let after = state-load
    assert $after.running "toggle: left the timer stopped"
    assert ($after.paused == ($state.running and not $state.paused)) $"toggle: paused ($state.paused) became ($after.paused)"
}

def "main locked skip" []: nothing -> nothing { phase-advance }

# a timer that fired while a pause or skip held the lock is stale
def "main locked _elapsed" []: nothing -> nothing {
    let state = state-load
    if not $state.running or $state.paused or $state.endsAt > (epoch-now) { return }
    phase-advance --chime
    assert ((state-load).endsAt > $state.endsAt) $"_elapsed: the phase after ($state.phase) ends no later"
}
