#!/usr/bin/env -S nu --no-config-file
# Quick capture from the launcher (+ task, ! reminder, # note): one line in, a confirmation out.

const HERE = path self | path expand | path dirname
use std/assert
use ($HERE | path join lib shell.nu) [action-notify shell-call]

# under home; Paths.inbox in QML, which the tasks panel and the launcher show
const INBOX = "sync/notes/inbox.md"
const TASK_GLYPH = "\u{f0ae}"
const NOTE_GLYPH = "\u{f0f6}"
const BELL_GLYPH = "\u{f009e}"
# AppSearch.qml sets it, so a failed capture reopens the launcher on the typed line
const LAUNCHER_ENV = "CAPTURE_FROM_LAUNCHER"
# a day, and the hour a dst change adds, twice for the gap a skipped time moves on by
const CLOCK_AHEAD_MAX = 26hr
const TASK_SYNC_UNIT = "task-sync.service"
# reminder.nu's REMINDER_CALLER_NOTIFIES: it prints its failure for capture-fail instead of a second notification
const REMINDER_CALLER_NOTIFIES_ENV = "REMINDER_CALLER_NOTIFIES"

# the line as typed, in the notification so it can be copied back, and back in the launcher when it came from there
def capture-fail [glyph: string, title: string, reason: string, line: string]: nothing -> nothing {
    assert ($line =~ '^[+!#] ') $"capture-fail: '($line)' would not reopen a capture mode"
    assert ($title != "") "capture-fail: no title"
    assert (($env | get --optional $LAUNCHER_ENV) in [null "1"]) $"capture-fail: ($LAUNCHER_ENV) is ($env | get --optional $LAUNCHER_ENV)"
    action-notify $glyph $title $"($reason)\n($line)"
    if ($env | get --optional $LAUNCHER_ENV) == "1" { try { shell-call appsearch openWith $line | ignore } }
    exit 1
}

# taskwarrior's compact UTC form, 20261120T230000Z
def task-date-format [value: string]: nothing -> string {
    assert ($value ends-with "Z") $"task-date-format: ($value) is not in UTC"
    let local = $value | str replace --regex 'Z$' '+0000' | into datetime --format '%Y%m%dT%H%M%S%z' | date to-timezone local
    $local | format date (if ($local | format date '%H:%M') == "00:00" { '%a %-d %b' } else { '%a %-d %b %-H:%M' })
}

# what taskwarrior stored, so a word it took as an attribute (re:) shows as missing
def task-summary [id: string]: nothing -> string {
    assert ($id =~ '^\d+$') $"task-summary: '($id)' is a filter, not an id"
    let task = ^task rc.verbose=nothing rc.json.array=on $id export | from json | first
    assert ($task.id == ($id | into int)) $"task-summary: asked for ($id), got ($task.id)"
    [
        $task.description
        ($task.project? | default "")
        (if $task.due? != null { $"due (task-date-format $task.due)" } else { "" })
        (if $task.scheduled? != null { $"scheduled (task-date-format $task.scheduled)" } else { "" })
    ] | where $it != "" | str join ", "
}

# --wrapped with untyped words: true, null, -v, --help, 0123 all reach taskwarrior as typed
def --wrapped "main task" [...words]: nothing -> nothing {
    let words = $words | each { into string }

    if ($words | is-empty) { error make {msg: "nothing to add"} }

    let typed = $words | str join " "
    let r = ^task rc.confirmation=no rc.verbose=new-id add ...$words | complete

    if $r.exit_code != 0 { capture-fail $TASK_GLYPH "Task not added" ($r.stderr | str trim) $"+ ($typed)" }

    let id = $r.stdout | parse --regex 'Created task (?<id>\d+)' | get --optional 0.id
    action-notify $TASK_GLYPH "Task added" (if $id == null { $typed } else { try { task-summary $id } catch { $typed } })

    try { shell-call tasks refresh | ignore }
    try { ^systemctl --user start --no-block $TASK_SYNC_UNIT o+e>| ignore }
}

# 90, 10m, 2h, 1h30m: whole minutes, null when not a duration; ReminderFlowModel.js minutesOf reads the same
export def minutes-of [text: string]: nothing -> any {
    let m = $text | parse --regex '(?i)^(?:(?<h>\d+)h)?(?:(?<m>\d+)(?:m|min|mins|minutes)?)?$' | get --optional 0

    # an unmatched optional group reads as null or empty depending on the nu version
    let h = $m.h? | default ""
    let mm = $m.m? | default ""

    let hours = if $h == "" { 0 } else { $h | into int }
    let minutes = if $mm == "" { 0 } else { $mm | into int }
    let total = $hours * 60 + $minutes
    assert ($m != null or $total == 0) $"minutes-of: ($total) minutes from ($text), which is no duration"
    assert ($minutes <= $total) $"minutes-of: ($text) adds up to ($total)"

    if $total > 0 { $total } else { null }
}

# a wall-clock time on a day as a datetime; into datetime refuses one a dst change skips or repeats, so each of the
# day's offsets is tried: a repeated hour takes its first pass, a skipped one moves on by the gap (02:30 reads 03:30)
def local-datetime [day: string, time: string]: nothing -> datetime {
    assert ($day =~ '^\d{4}-\d\d-\d\d$') $"local-datetime: day ($day)"
    assert ($time =~ '^\d\d:\d\d:\d\d$') $"local-datetime: time ($time)"
    let midnight = $"($day) 00:00:00 +0000" | into datetime --format '%Y-%m-%d %H:%M:%S %z'

    # into int and back, not date to-timezone local: that one keeps today's offset all year
    let wall = {|at, format| $at | into int | into datetime --timezone local | format date $format }
    let offsets = [($midnight - 1day) ($midnight + 2day)] | each { do $wall $in '%z' } | uniq
    assert (($offsets | length) in 1..2) $"local-datetime: ($offsets | length) offsets around ($day)"

    let candidates = $offsets | each {|offset| $"($day) ($time) ($offset)" | into datetime --format '%Y-%m-%d %H:%M:%S %z' }
    let valid = $candidates | where {|at| (do $wall $at '%Y-%m-%d %H:%M:%S') == $"($day) ($time)" }

    let at = if ($valid | is-empty) { $candidates | first } else { $valid | math min }
    assert (($at - $midnight | math abs) < 2day) $"local-datetime: ($day) ($time) read as ($at)"
    $at
}

# 15:00, 9:05: the next epoch the clock reads it, null when not a time; ReminderFlowModel.js clockNext reads the same
export def clock-next [text: string]: nothing -> any {
    let m = $text | parse --regex '^(?<h>[01]?\d|2[0-3]):(?<m>[0-5]\d)$' | get --optional 0

    if $m == null { return null }

    let time = $"($m.h | fill -a r -c 0 -w 2):($m.m):00"
    let now = date now
    let today = local-datetime ($now | format date '%Y-%m-%d') $time

    # tomorrow's date at the same clock time, not 24 h later: a dst change makes that an hour off
    let at = if $today > $now { $today } else { local-datetime ($now + 1day | format date '%Y-%m-%d') $time }
    assert ($at > $now) $"clock-next: ($text) read as ($at), which has passed"
    assert ($at - $now < $CLOCK_AHEAD_MAX) $"clock-next: ($text) read as ($at), days away"

    $at | into int | $in // 1_000_000_000
}

# a nu error's message is its "x <msg>" line; a plain print --stderr is its first line
def stderr-reason [stderr: string]: nothing -> string {
    let lines = $stderr | lines | str trim | where $it != ""
    let message = $lines | where $it starts-with "x " | get --optional 0
    if $message != null { $message | str substring 2.. } else { $lines | get --optional 0 | default "reminder.nu failed" }
}

def --wrapped "main remind" [duration, ...message]: nothing -> nothing {
    let duration = $duration | into string
    let message = $message | each { into string }
    let line = $"! ([$duration ...$message] | str join ' ')"

    let minutes = minutes-of $duration
    let at = clock-next $duration

    if $minutes == null and $at == null {
        capture-fail $BELL_GLYPH "Reminder not set" $"not a duration or time: ($duration) \(90, 10m, 2h, 1h30m, 15:00\)" $line
    }

    # reminder.nu takes one or the other: the two grammars share no text
    assert (($minutes == null) != ($at == null)) $"remind: ($duration) reads as both a length and a time"
    assert ($minutes == null or $minutes > 0) $"remind: ($minutes) minutes"
    assert ($HERE | path join reminder.nu | path exists) $"remind: no reminder.nu beside ($HERE)"
    let when = if $at != null { [at $at] } else { [$minutes] }
    let r = with-env {$REMINDER_CALLER_NOTIFIES_ENV: "1"} { ^($HERE | path join reminder.nu) ...$when -- ...$message | complete }

    if $r.exit_code != 0 { capture-fail $BELL_GLYPH "Reminder not set" (stderr-reason $r.stderr) $line }
}

# one dated heading per day, newest entries at the bottom; nvim and the agents read it as plain markdown
def --wrapped "main note" [...words]: nothing -> nothing {
    let words = $words | each { into string }

    if ($words | is-empty) { error make {msg: "nothing to note"} }

    let text = $words | str join " "
    let inbox = $nu.home-dir | path join $INBOX

    try {
        mkdir ($inbox | path dirname)
        let heading = $"## (date now | format date '%Y-%m-%d')"
        assert ($heading =~ '^## \d{4}-\d\d-\d\d$') $"note: heading ($heading)"
        let has_heading = ($inbox | path exists) and (open --raw $inbox | lines | any {|line| $line == $heading })
        let prefix = if $has_heading { "" } else if ($inbox | path exists) { $"\n($heading)\n\n" } else { $"# Inbox\n\n($heading)\n\n" }
        assert ($prefix == "" or $prefix ends-with "\n\n") $"note: the heading runs into the entry: ($prefix | to nuon)"
        $"($prefix)- (date now | format date '%H:%M') ($text)\n" | save --append $inbox
    } catch {|err|
        capture-fail $NOTE_GLYPH "Not noted" $err.msg $"# ($text)"
    }

    action-notify $NOTE_GLYPH "Noted" $text
}

def main []: nothing -> nothing {
    let usage = "qs-capture task <words> | remind <90|10m|2h|1h30m|15:00> <message> | note <words>"
    let verbs = scope commands | where name =~ '^main \w' | get name | str replace "main " ""
    assert ($verbs | all {|verb| $usage | str contains $" ($verb) " }) $"capture: the usage leaves out one of ($verbs | str join ' ')"
    print $usage
}
