#!/usr/bin/env -S nu --no-config-file

const HERE = path self | path expand | path dirname
use ($HERE | path join lib shell.nu) [SHELL_CONFIG action-notify epoch-now epoch-to-calendar json-save-atomic sounds-on]

const CONFIG_PATH = ($SHELL_CONFIG | path join pomodoro.json)
const CONFIG_DEFAULT = {focus: 25, break: 5, long: 15, cycles: 4}
const DOT = ($nu.home-dir | path join .local bin dot)
const UNIT_PREFIX = "quickshell-pomodoro"
const GLYPH = "\u{f051f}"
const PHASE_LABELS = {work: "Focus", break: "Break", long: "Long break"}
const CHIME = ($SHELL_CONFIG | path join sounds pomodoro.oga)
const CHIME_VOLUME = 0.3
const CHIME_TIMEOUT = "3s"

def config-load []: nothing -> record {
    $CONFIG_DEFAULT | merge (try { open $CONFIG_PATH } catch { {} })
}

# the config's lengths under the state's phase names
def lengths-of [config: record]: nothing -> record {
    {work: $config.focus, break: $config.break, long: $config.long, cycles: $config.cycles}
}

# In the bare runtime dir, which exists from login: the shell's watch on a file under a missing dir never fires.
def state-path []: nothing -> path { $env.XDG_RUNTIME_DIR | path join quickshell-pomodoro.json }

def lock-path []: nothing -> path { $env.XDG_RUNTIME_DIR | path join quickshell-pomodoro.lock }

# state-save and timer-arm as one unit: two rapid "set" calls would leave endsAt and the armed timer disagreeing
def with-lock [...rest: string]: nothing -> nothing {
    ^flock (lock-path) $nu.current-exe --no-config-file ($env.CURRENT_FILE | path expand) locked ...$rest
}

def state-load []: nothing -> record {
    if (state-path | path exists) { open (state-path) } else { {running: false, paused: false} }
}

def state-save [state: record]: nothing -> nothing {
    json-save-atomic ($state | select --optional running paused phase endsAt cycle remaining work break long cycles) (state-path)
}

# Plays in the foreground: the timer's unit kills background children on exit.
def chime-play []: nothing -> nothing {
    if ($CHIME | path exists) and (sounds-on) {
        ^timeout $CHIME_TIMEOUT pw-play --media-role Notification --volume $CHIME_VOLUME $CHIME | complete | ignore
    }
}

def clock [seconds: int]: nothing -> string { $"($seconds // 60):($seconds mod 60 | fill -a r -c 0 -w 2)" }

def timer-cancel []: nothing -> nothing {
    let timers = systemctl --user list-timers --all --output=json $"($UNIT_PREFIX)-*.timer" | from json | get unit
    if ($timers | is-not-empty) { systemctl --user stop ...$timers }
}

# Wall-clock like endsAt: a monotonic timer pauses in suspend and leaves the card at 00:00.
def timer-arm [ends_at: int]: nothing -> nothing {
    timer-cancel
    (systemd-run --user --quiet --collect $"--on-calendar=(epoch-to-calendar $ends_at)" --timer-property=AccuracySec=1s
        $"--unit=($UNIT_PREFIX)-(date now | into int)" flock (lock-path) $nu.current-exe --no-config-file
        ($env.CURRENT_FILE | path expand) locked _elapsed)
}

def phase-start [state: record, phase: string, seconds: int]: nothing -> nothing {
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

    if $chime { chime-play }
}

# a running timer takes the new lengths: the current phase keeps its elapsed time against its new length
def retime []: nothing -> nothing {
    let state = state-load

    if not $state.running { return }

    let config = config-load
    let lengths = lengths-of $config

    let total = ($state | get $state.phase) * 60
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
}

def "main locked stop" []: nothing -> nothing {
    timer-cancel
    rm -f (state-path)
    action-notify $GLYPH "Pomodoro stopped"
}

def "main locked pause" []: nothing -> nothing {
    let state = state-load

    if not $state.running or $state.paused { return }

    let remaining = [($state.endsAt - (epoch-now)) 0] | math max
    timer-cancel
    state-save ($state | merge {paused: true, endsAt: 0, remaining: $remaining})

    action-notify $GLYPH "Pomodoro paused" $"(clock $remaining) left"
}

def "main locked resume" []: nothing -> nothing {
    let state = state-load

    if not $state.paused { return }

    let remaining = if $state.remaining > 0 { $state.remaining } else { 60 }
    phase-start $state $state.phase $remaining
    action-notify $GLYPH "Pomodoro resumed" $"(clock $remaining) left"
}

def "main locked toggle" []: nothing -> nothing {
    let state = state-load
    if not $state.running { main locked start } else if $state.paused { main locked resume } else { main locked pause }
}

def "main locked skip" []: nothing -> nothing { phase-advance }

def "main locked retime" []: nothing -> nothing { retime }

# a timer that fired while a pause or skip held the lock is stale
def "main locked _elapsed" []: nothing -> nothing {
    let state = state-load
    if not $state.running or $state.paused or $state.endsAt > (epoch-now) { return }
    phase-advance --chime
}
