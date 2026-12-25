#!/usr/bin/env -S nu --no-config-file

const HERE = path self | path expand | path dirname
use std/assert
use ($HERE | path join lib shell.nu) [
    EPOCH_S_MAX SHELL_CONFIG action-notify epoch-now epoch-to-calendar json-save-atomic shell-call xdg-path
]

const UNIT_PREFIX = "quickshell-reminder-"
# <prefix><minutes>m-<nanoseconds it was set at>
const UNIT_FORM = '^quickshell-reminder-\d+m-\d+$'
const BELL_GLYPH = "\u{f009e}"
const LIST_GLYPH = "\u{f088c}"
const ALERT = ($SHELL_CONFIG | path join scripts alert.nu)
# a time rearm finds already past fires this long after it, once the shell that shows the card is up
const MISSED_DELAY_S = 30
# a calendar time this close to now could pass before systemd-run arms it
const ARM_MARGIN_S = 2
# set by capture.nu, which reports a failure itself: the reason goes to stderr, not into a notification
const CALLER_NOTIFIES_ENV = "REMINDER_CALLER_NOTIFIES"
const REMAINING_UNITS = [[seconds suffix]; [86400 d] [3600 h] [60 m] [1 s]]

# the index TimerState.qml watches; gone on reboot, rebuilt from the records. Beside, not under, a dir of its own:
# a watch whose parent is missing at start never sees the file appear
def index-path []: nothing -> path {
    assert (($env.XDG_RUNTIME_DIR | path type) == dir) $"index-path: no runtime dir ($env.XDG_RUNTIME_DIR)"
    $env.XDG_RUNTIME_DIR | path join quickshell-reminders.json
}

# one {unit, at, message, clock} per pending reminder, kept across a reboot so rearm can bring it back
def record-dir []: nothing -> path { xdg-path state quickshell reminders }

def record-path [unit: string]: nothing -> path {
    assert ($unit =~ $UNIT_FORM) $"record-path: ($unit) is no reminder"
    record-dir | path join $"($unit).json"
}

def record-load [unit: string]: nothing -> record {
    let path = record-path $unit
    let record = {unit: $unit, at: 0, message: "", clock: false} | merge (if ($path | path exists) { open $path } else { {} })
    assert ($record.unit == $unit) $"record-load: ($path) holds ($record.unit)"
    assert ($record.at >= 0) $"record-load: ($unit) due at ($record.at)"
    assert (($record.message | describe) == string) $"record-load: ($unit) named ($record.message | to nuon)"
    assert (($record.clock | describe) == bool) $"record-load: ($unit) with clock ($record.clock | to nuon)"
    $record
}

def record-save [record: record]: nothing -> nothing {
    assert ($record.at > 0) $"record-save: ($record.unit) due at ($record.at), the next rearm would call it missed"
    assert (($record.message | describe) == string) $"record-save: ($record.unit) named ($record.message | to nuon)"
    assert (($record.clock | describe) == bool) $"record-save: clock ($record.clock | to nuon)"
    json-save-atomic $record (record-path $record.unit)
}

# the minutes in the unit name, for the "<n>m reminder" label
def unit-minutes [unit: string]: nothing -> int {
    assert ($unit =~ $UNIT_FORM) $"unit-minutes: ($unit) is no reminder"
    let minutes = $unit | parse $"($UNIT_PREFIX){minutes}m-{set_at}" | get 0.minutes | into int
    assert ($minutes >= 1) $"unit-minutes: ($unit) is ($minutes) minutes long"
    $minutes
}

def unit-from-target [target: string, verb: string]: nothing -> string {
    assert ($verb in [cancel rename]) $"unit-from-target: no verb ($verb)"
    let unit = $target | str replace -r '\.(timer|service)$' ''
    if $unit !~ $UNIT_FORM { error make {msg: $"refusing to ($verb) non-reminder unit '($target)'"} }
    $unit
}

def epoch-to-date [epoch: int]: nothing -> datetime {
    assert ($epoch >= 0) $"epoch-to-date: ($epoch)"
    assert ($epoch <= $EPOCH_S_MAX) $"epoch-to-date: ($epoch) is not in seconds"
    $epoch * 1_000_000_000 | into datetime | date to-timezone local
}

def epoch-format-time [epoch: int]: nothing -> string {
    assert ($epoch > 0) "epoch-format-time: a reminder without a time would read as 1970"
    let at = epoch-to-date $epoch
    $at | format date (if ($at | format date '%F') == (date now | format date '%F') { '%-H:%M' } else { '%a %-d %b %-H:%M' })
}

# TimerState.qml's remainingText mirrors it: keep the two in sync. The largest unit reached, then the next one unless 0.
def remaining-format [seconds: int]: nothing -> string {
    assert ($seconds > 0) $"remaining-format: ($seconds)s left"
    assert (($REMAINING_UNITS | last).seconds == 1) "remaining-format: a rest below the smallest unit would be lost"
    let reached = $REMAINING_UNITS | enumerate | where item.seconds <= $seconds
    let index = $reached | get 0?.index | default (($REMAINING_UNITS | length) - 1)
    let major = $REMAINING_UNITS | get $index
    assert ($major.seconds <= $seconds) $"remaining-format: ($seconds)s in ($major.suffix)"

    let text = $"($seconds // $major.seconds)($major.suffix)"
    let minor = $REMAINING_UNITS | get --optional ($index + 1)
    let rest = if $minor == null { 0 } else { ($seconds mod $major.seconds) // $minor.seconds }

    let span = if $rest > 0 { $"($text) ($rest)($minor.suffix)" } else { $text }
    let rest_seconds = if $minor == null { 0 } else { $rest * $minor.seconds }
    assert ($rest_seconds < $major.seconds) $"remaining-format: ($seconds)s as ($span), its rest is a whole ($major.suffix)"
    assert ($span =~ '^[1-9]\d*[dhms]( [1-9]\d*[dhms])?$') $"remaining-format: ($seconds)s as ($span)"
    $span
}

def reminder-list []: nothing -> table {
    let now = epoch-now

    let reminders = ^systemctl --user list-timers --all --output=json $"($UNIT_PREFIX)*.timer" | from json
    | each {|timer| {timer: $timer.unit, at: (($timer.next | default 0) // 1_000_000)} }
    | where at > $now
    | each {|timer|
        let unit = $timer.timer | str replace -r '\.timer$' ''
        let minutes = unit-minutes $unit
        let record = record-load $unit
        let at_time = epoch-to-date $timer.at | format date "%-H:%M"

        let label = if $record.message != "" { $record.message } else if $record.clock { $"reminder at ($at_time)" } else {
            $"($minutes)m reminder"
        }

        {
            unit: $unit, timer: $timer.timer, minutes: $minutes, message: $record.message, label: $label,
            remaining: (remaining-format ($timer.at - $now)), remainingSeconds: ($timer.at - $now), at: $timer.at,
            atTime: $at_time
        }
    }

    assert ($reminders | all {|r| $r.timer == $"($r.unit).timer" }) $"reminder-list: a timer of another unit: ($reminders | to nuon)"
    assert ($reminders | all {|r| $r.label != "" }) $"reminder-list: a reminder without a label: ($reminders | to nuon)"
    assert ($reminders | all {|r| $r.atTime =~ '^\d{1,2}:\d\d$' }) $"reminder-list: a time that is no clock time: ($reminders | to nuon)"
    assert (($reminders | get unit | uniq | length) == ($reminders | length)) $"reminder-list: a unit twice: ($reminders | to nuon)"
    $reminders
}

def index-write []: nothing -> nothing {
    let reminders = reminder-list
    assert ($reminders | all {|r| $r.remainingSeconds > 0 }) $"index-write: a reminder already due: ($reminders | to nuon)"
    json-save-atomic {reminders: $reminders} (index-path)
}

# wall-clock, so a suspend neither delays it nor drops it: a time passed while asleep fires on resume
# RemainAfterElapse=no: a fired timer unloads, so rearm sees it gone and arms a missed reminder again
def timer-arm [unit: string, at: int]: nothing -> record {
    assert ($unit =~ $UNIT_FORM) $"timer-arm: ($unit) is no reminder"
    assert ($env.CURRENT_FILE | path exists) $"timer-arm: the timer would call a missing ($env.CURRENT_FILE)"
    (^systemd-run --user --quiet --collect $"--on-calendar=(epoch-to-calendar $at)" --timer-property=AccuracySec=1s
        --timer-property=RemainAfterElapse=no $"--unit=($unit)"
        ($env.CURRENT_FILE | path expand) _fire $unit) | complete
}

# the minutes in the unit name are reminder-list's "<n>m reminder" label; --clock labels it by the time of day
def reminder-set [at: int, message: string, --clock]: nothing -> nothing {
    let now = epoch-now
    if $at > $EPOCH_S_MAX { error make {msg: $"($at) is further ahead than a clock reads"} }
    assert ($at > $now) $"reminder-set: due at ($at), which has passed"
    let minutes = [1 ((($at - $now) / 60) | math round)] | math max

    # nanoseconds: two reminders of the same length set in one second would share a unit
    let unit = $"($UNIT_PREFIX)($minutes)m-(date now | into int)"
    assert ($unit =~ $UNIT_FORM) $"reminder-set: ($unit) is not in the form the other verbs read"
    record-save {unit: $unit, at: $at, message: $message, clock: $clock}

    let armed = timer-arm $unit $at
    if $armed.exit_code != 0 {
        rm -f (record-path $unit)
        let reason = $armed.stderr | str trim
        if ($env | get --optional $CALLER_NOTIFIES_ENV) == "1" {
            print --stderr $reason
        } else { action-notify $BELL_GLYPH "Reminder not set" $reason }
        exit 1
    }

    index-write
    assert (record-path $unit | path exists) $"reminder-set: ($unit) armed without a record, a reboot would drop it"
}

# --wrapped mains: a typed one evals `--x=(cmd)` after `--` as nu code; callers end the flags with `--`, dropped here
def message-from-words [words: list]: nothing -> string {
    $words | skip (if ($words | get --optional 0) == "--" { 1 } else { 0 }) | str join " " | str trim
}

def --wrapped main [...words]: nothing -> nothing {
    if ($words | get --optional 0) in ["-i" "--interactive"] {
        shell-call shell summon panel.reminders "{}"
        return
    }

    let minutes = try { $words.0 | into int } catch { 0 }
    if $minutes <= 0 { error make {msg: "want <minutes> [-- message], or -i for the panel"} }

    let message = message-from-words ($words | skip 1)
    let at = (epoch-now) + $minutes * 60
    reminder-set $at $message

    let span = remaining-format ($minutes * 60)
    let title = if $message != "" { $"($message) in ($span)" } else { $"Reminder set for ($span)" }
    action-notify $BELL_GLYPH $title $"Due at (epoch-format-time $at)"
}

# at a wall-clock time, seconds since the epoch
def --wrapped "main at" [epoch, ...words]: nothing -> nothing {
    let epoch = $epoch | into int
    let now = epoch-now

    if $epoch <= $now + $ARM_MARGIN_S { error make {msg: $"($epoch) is not in the future"} }

    let message = message-from-words $words
    reminder-set $epoch $message --clock

    let time = epoch-format-time $epoch
    let title = if $message != "" { $"($message) at ($time)" } else { $"Reminder set for ($time)" }
    action-notify $BELL_GLYPH $title $"Due in (remaining-format ($epoch - $now))"
}

def "main show" [--json (-j)]: nothing -> nothing {
    if $json { print ({reminders: (reminder-list)} | to json -r); return }
    let lines = reminder-list | each { $"($in.label) in ($in.remaining) \(($in.atTime)\)" }
    action-notify $LIST_GLYPH "Upcoming reminders" (if ($lines | is-empty) { "None" } else { $lines | str join "\n" })
}

def "main list" [--json (-j)]: nothing -> nothing { main show --json=$json }

def "main cancel" [target: string]: nothing -> nothing {
    let unit = unit-from-target $target cancel
    let pending = reminder-list | where unit == $unit | get --optional 0

    if $pending == null { error make {msg: $"no pending reminder ($unit)"} }

    assert ($pending.timer == $"($unit).timer") $"cancel: ($unit) runs as ($pending.timer)"
    # 5: a unit no longer loaded, a timer that fired or one a reboot dropped before the rearm
    let stop = do { ^systemctl --user stop $"($unit).timer" $"($unit).service" } | complete
    if $stop.exit_code not-in [0 5] { error make {msg: $"stopping ($unit) failed: ($stop.stderr | str trim)"} }

    rm -f (record-path $unit)
    index-write
    action-notify $BELL_GLYPH "Reminder cancelled" $pending.label
    assert (not (record-path $unit | path exists)) $"cancel: ($unit) kept its record, the next rearm would bring it back"
    assert ($unit not-in (open (index-path) | get reminders | each { $in.unit })) $"cancel: ($unit) is still in the index"
}

# name a pending reminder, or with no name drop it back to "<n>m reminder"
def --wrapped "main rename" [target, ...words]: nothing -> nothing {
    let unit = unit-from-target ($target | into string) rename
    let pending = reminder-list | where unit == $unit | get --optional 0
    if $pending == null { error make {msg: $"no pending reminder ($unit)"} }

    # the record's own time, not the timer's: a rearmed missed reminder fires later than it was due
    let record = record-load $unit
    record-save ($record | merge {at: (if $record.at > 0 { $record.at } else { $pending.at }), message: (message-from-words $words)})
    index-write
    let saved = record-load $unit
    assert ($saved.message == (message-from-words $words)) $"rename: ($unit) is named ($saved.message | to nuon)"
    assert ($record.at == 0 or $saved.at == $record.at) $"rename: ($unit) moved from ($record.at) to ($saved.at)"
}

def "main clear" []: nothing -> nothing {
    let units = ^systemctl --user list-timers --all --output=json $"($UNIT_PREFIX)*.timer" | from json
    let named = $units | each { [$in.unit $in.activates] } | flatten
    assert ($named | all { str starts-with $UNIT_PREFIX }) $"clear: would stop another's unit: ($named | to nuon)"
    if ($named | is-not-empty) { ^systemctl --user stop ...$named }

    rm -f ...(glob (record-dir | path join $"($UNIT_PREFIX)*.json"))
    index-write
    action-notify $LIST_GLYPH "Reminders cleared"
    assert (glob (record-dir | path join $"($UNIT_PREFIX)*.json") | is-empty) "clear: a record is left, the next rearm would bring it back"
}

# the timer's own command: alert.nu so an elapsed reminder does not auto-expire, then drop it from the index.
# Nothing shown (no shell, no notification daemon: a lingering session while logged out) keeps the record as missed,
# so the next rearm fires it again, and fails the unit so the journal has it.
def "main _fire" [unit: string]: nothing -> nothing {
    assert ($unit =~ $UNIT_FORM) $"_fire: ($unit) is no reminder"
    let record = record-load $unit
    let title = if $record.message != "" { $record.message } else { "Time's up" }

    let body = if ($record.missed? | default false) { $"missed at (epoch-format-time $record.at)" } else if $record.clock {
        $"reminder for (epoch-format-time $record.at)"
    } else { $"(unit-minutes $unit)m reminder" }

    assert ($title != "") $"_fire: ($unit) has no title"
    let shown = do { ^$ALERT ({title: $title, body: $body, glyph: $BELL_GLYPH, kind: reminder, message: $record.message} | to json -r) } | complete

    if $shown.exit_code != 0 {
        record-save ($record | merge {missed: true})
        index-write
        print --stderr $"($unit) not shown, kept for the next rearm: ($shown.stderr | str trim)"
        exit 1
    }

    rm -f (record-path $unit)
    index-write
}

# once a session (quickshell-reminders-rearm.service): a reboot or logout took the timers, the records survived
def "main rearm" []: nothing -> nothing {
    let now = epoch-now
    let records = glob (record-dir | path join $"($UNIT_PREFIX)*.json") | each {|path| record-load ($path | path parse | get stem) }
    assert ($records | all {|r| $r.at > 0 }) $"rearm: a record without a time: ($records | to nuon)"
    assert ($MISSED_DELAY_S > $ARM_MARGIN_S) "rearm: a missed reminder could pass again before it is armed"

    for record in $records {
        if (^systemctl --user is-active --quiet $"($record.unit).timer" | complete | get exit_code) == 0 { continue }

        let missed = $record.at <= $now + $ARM_MARGIN_S
        if $missed { record-save ($record | merge {missed: true}) }

        let armed = timer-arm $record.unit (if $missed { $now + $MISSED_DELAY_S } else { $record.at })
        if $armed.exit_code != 0 {
            let label = if $record.message != "" { $record.message } else { $"reminder at (epoch-format-time $record.at)" }
            action-notify $BELL_GLYPH "Reminder not restored" $"($label)\n($armed.stderr | str trim)"
        }
    }

    index-write
}
