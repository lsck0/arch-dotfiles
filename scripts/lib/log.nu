# Lines to stderr at DOT_LOG's level, every record as json in <runs>/<id>.jsonl.

use state.nu [state-dir clock-now file-trim SYSTEM_STATE]
use style.nu [styled progress-clear]

export const LOG_LEVELS = [TRACE DEBUG INFO WARN ERROR PANIC]
const LEVEL_DEFAULT = "INFO"
const RUNS_KEEP = 50
const RUNS_READ_ONLY_KEEP = 20
const RUN_READ_ONLY_MARK = '"read_only":true'
const STREAM_TAIL_LINES = 5
# a bounded process past its deadline gets TERM, and KILL this much later
const BOUND_GRACE = 5sec
const BOUND_MARK_LENGTH = 16
# a timed-out module's job is killed before bounded and command-stream remove these; pipeline-apply prunes old ones
export const BOUND_PREFIX = "dot-bound-"
export const STREAM_PREFIX = "dot-stream-"
const ERROR_AT = '\[(?<file>[^\]\s]+):(?<line>\d+):\d+\]'
const ERROR_MARK = '^(x|\x{d7}) '
const LEVEL_ROLES = {TRACE: dim, DEBUG: dim, WARN: warn, ERROR: error, PANIC: error}
const NOTE_MARK = "note: "

# An unrecognized DOT_LOG ranks as LEVEL_DEFAULT rather than crashing every log call.
def rank [level: string]: nothing -> int {
    let known = $level | str uppercase | if $in in $LOG_LEVELS { $in } else { $LEVEL_DEFAULT }
    $LOG_LEVELS | enumerate | where item == $known | get 0.index
}

export def since-ms [start: datetime]: nothing -> int {
    (date now) - $start | into int | $in // 1_000_000
}

export def runs-dir []: nothing -> path {
    if (is-admin) { $SYSTEM_STATE | path join runs } else { with-env {DOT_LAYER: user} { state-dir | path join runs } }
}

# Prints message at or above DOT_LOG and appends it with fields to the run file, if a run is open.
export def log-record [level: string, message: string, fields: record = {}]: nothing -> nothing {
    if (rank $level) >= (rank ($env.DOT_LOG? | default $LEVEL_DEFAULT)) {
        let prefix = if $level == "INFO" { "" } else { styled ($LEVEL_ROLES | get --optional $level | default dim) $"($level | str lowercase): " }
        let message = if ($message | str starts-with $NOTE_MARK) { $"(styled note $NOTE_MARK)($message | str substring ($NOTE_MARK | str length)..)" } else { $message }
        if ($env.DOT_PROGRESS_LIVE? == "1") { progress-clear }
        print -e $"(styled tag $"($env.LOG_TAG? | default dotfiles):") ($prefix)($message)"
    }

    if ($env.DOT_RUN_FILE? | is-empty) { return }

    {
        time: (date now | format date "%+")
        level: $level
        run: $env.DOT_RUN_ID
        span: ($env.DOT_SPAN? | default "")
        module: ($env.DOTFILES_MODULE? | default "")
        verb: ($env.DOT_VERB? | default "")
        msg: ($message | ansi strip)
    } | merge $fields | $"($in | to json --raw)\n" | save --append $env.DOT_RUN_FILE
}

export def log-debug [message: string, fields: record = {}]: nothing -> nothing { log-record DEBUG $message $fields }

export def log-info [message: string, fields: record = {}]: nothing -> nothing { log-record INFO $message $fields }

export def log-warn [message: string, fields: record = {}]: nothing -> nothing { log-record WARN $message $fields }
# Something the person has to do, not a fault.
export def log-note [message: string, fields: record = {}]: nothing -> nothing { log-record INFO $"note: ($message)" ($fields | merge {kind: note}) }

export def log-err [message: string, fields: record = {}]: nothing -> nothing { log-record ERROR $message $fields }

# Signals every process whose environment holds all of marks ("KEY=value"), setsid'd ones included, this nu excepted.
export def procs-kill [marks: list<string>, signal: string = "KILL"]: nothing -> nothing {
    let pids = glob /proc/[0-9]*/environ | each {|f|
        let environ = try { open --raw $f | decode utf-8 | split row (char nul) } catch { [] }
        if ($marks | all {|m| $m in $environ }) { $f | path dirname | path basename }
    } | compact | where $it != ($nu.pid | into string)

    if ($pids | is-not-empty) { ^kill $"-($signal)" ...$pids | complete | ignore }
}

# Runs body with a mark in its environment; past timeout every process carrying it, setsid'd ones too, gets TERM.
export def bounded [timeout: duration, body: closure]: nothing -> record {
    let mark = $"DOT_BOUND_(random chars --length $BOUND_MARK_LENGTH)"
    # a directory of its own (700): nobody else can make the marker appear
    let private = mktemp --directory --tmpdir $"($BOUND_PREFIX)XXXXXX"
    let fired = $private | path join fired

    let watchdog = job spawn {
        sleep $timeout
        touch $fired
        procs-kill [$"($mark)=1"] TERM
        sleep $BOUND_GRACE
        procs-kill [$"($mark)=1"] KILL
    }

    let run = try { {value: (with-env {$mark: "1"} { do $body }), error: null} } catch {|e| {value: null, error: $e} }
    try { job kill $watchdog }
    let timed_out = $fired | path exists
    rm --recursive --force $private
    if $timed_out { return {value: null, timed_out: true} }
    if $run.error != null { $run.error.raw }
    {value: $run.value, timed_out: false}
}

# setsid and no stdin: a background command touching dot's pty is stopped for good. Past timeout its tree is killed.
export def command-stream [tag: string, argv: list, timeout: duration]: nothing -> record {
    let log = mktemp --tmpdir $"($STREAM_PREFIX)XXXXXX"

    let run = bounded $timeout {
        try {
            null | ^setsid --wait ...$argv o+e>| tee { save --force $log } | lines | each {|l| print -e $"($tag) | ($l)" } | ignore
            0
        } catch {|e| if $e.exit_code? == null { rm $log; $e.raw } else { $e.exit_code } }
    }

    let output = try { open --raw $log } catch { "" }
    rm --force $log
    {exit_code: $run.value, timed_out: $run.timed_out, output: $output, tail: ($output | lines | last $STREAM_TAIL_LINES | str join "\n")}
}

# Falls back to the run's own failures file: a crash here must not take down the run.
export def fail [message: string, fields: record = {}]: nothing -> nothing {
    log-err $message ($fields | merge {kind: failure})
    let target = if ($env.FAILURES_FILE? | is-not-empty) { $env.FAILURES_FILE } else { $env.DOT_RUN_FILE? | default "" | str replace ".jsonl" ".failures" }
    if $target != "" { $"($message)\n" | save --append $target }
}

# Collects every fail of this phase into file, empty at the start.
export def --env failures-begin [file: path]: nothing -> nothing {
    $env.FAILURES_FILE = $file
    "" | save --force $file
}

# The failures this phase collected, which ends the collection.
export def --env failures-take []: nothing -> string {
    let file = $env.FAILURES_FILE? | default ""
    hide-env --ignore-errors FAILURES_FILE
    if ($file | is-empty) { return "" }
    file-trim $file
}

def runs-list []: nothing -> record {
    let files = glob (runs-dir | path join "*.jsonl") | sort
    let read_only = if ($files | is-empty) { [] } else { ^grep --files-with-matches --fixed-strings $RUN_READ_ONLY_MARK ...$files | complete | get stdout | lines }
    {files: $files, read_only: $read_only}
}

# The newest run file that could change something, null without one.
export def run-last-changed []: nothing -> any {
    let runs = runs-list
    $runs.files | where $it not-in $runs.read_only | last
}

# A run file's records: an unparsable line is skipped with a warning, a file pruned since it was listed has none.
export def run-records [file: path]: nothing -> list<record> {
    let raw = try { open --raw $file } catch {|err| if ($file | path exists) { $err.raw } else { return [] } }
    # a newline first: decode reads a leading ff fe or fe ff as a byte order mark and the whole file as utf-16
    let lines = $raw | into binary | bytes add 0x[0a] | decode utf-8 | lines | where ($it | str trim) != ""

    # a json list answers a column with a list, never null: only a record is one
    let records = $lines | each {|l|
        try { let r = $l | from json; if ($r | describe | str starts-with record) and $r.level? != null and $r.msg? != null { $r } } catch { null }
    } | compact

    let bad = ($lines | length) - ($records | length)
    if $bad > 0 { log-warn $"($file): ($bad) unreadable lines skipped" }

    $records
}

# Opens a run file and prunes old ones, keeping RUNS_KEEP changing and RUNS_READ_ONLY_KEEP read-only runs.
export def --env run-begin [name: string, --read-only]: nothing -> nothing {
    $env.DOT_RUN_ID = $"(clock-now | format date '%Y%m%dT%H%M%S')-(random chars --length 4 | str lowercase)"
    $env.DOT_RUN_FILE = runs-dir | path join $"($env.DOT_RUN_ID).jsonl"
    $env.DOT_SPAN = ""
    mkdir (runs-dir)
    let pointer = $env.DOT_RUN_POINTER? | default ""
    if $pointer != "" and ($pointer | path exists) and (open --raw $pointer | is-empty) { $env.DOT_RUN_FILE | save --force $pointer }
    let runs = runs-list
    let changing = $runs.files | where $it not-in $runs.read_only

    # two runs starting together prune the same files; the one that loses the race finds them gone mid-rm
    ($changing | drop $RUNS_KEEP) ++ ($runs.read_only | drop $RUNS_READ_ONLY_KEEP) | each {|f| try { rm --force $f } } | ignore

    # a run's side files (.failures, .install-failures) go with its log
    glob (runs-dir | path join "*failures") | where {|f| not ($f | str replace --regex '\.[a-z-]*failures$' '.jsonl' | path exists) }
        | each {|f| try { rm --force $f } } | ignore

    log-debug $"run ($name)" {kind: run, target: $name, read_only: $read_only}
}

# Runs body as a traced span; child processes inherit it, and an error still closes it before rethrowing.
export def span [name: string, fields: record, body: closure]: nothing -> any {
    let id = random chars --length 8 | str lowercase
    let start = date now
    let base = {span: $id, parent: ($env.DOT_SPAN? | default ""), kind: span, target: $name} | merge $fields

    with-env {DOT_SPAN: $id} {
        log-record TRACE $"begin ($name)" ($base | insert phase begin)
        let result = try { {ok: true, value: (do $body)} } catch {|err| {ok: false, error: $err} }
        let ms = since-ms $start

        log-record TRACE $"end ($name)" ($base | merge {phase: end, ms: $ms, outcome: (if $result.ok { "ok" } else { "error" })})
        if not $result.ok { $result.error.raw }

        $result.value
    }
}

# One line from a rendered nushell error: the first file:line it points at, then its message.
export def error-brief [rendered: string, --root: path]: nothing -> string {
    let rows = $rendered | lines | str trim | where $it != ""
    let message = $rows | where $it =~ $ERROR_MARK | get --optional 0 | default ($rows | get --optional 0 | default "unknown error") | str replace --regex $ERROR_MARK "" | str trim --right --char "."
    let at = $rendered | parse --regex $ERROR_AT | where file != "<commandline>" | get --optional 0

    if $at == null { return $message }
    let file = if $root != null and ($at.file | str starts-with $"($root)/") { $at.file | path relative-to $root } else { $at.file }

    $"($file):($at.line): ($message)"
}

# Sends the run's records at INFO and above to the journal as SYSLOG_IDENTIFIER=dot.
export def run-journal []: nothing -> nothing {
    if ($env.DOT_RUN_FILE? | is-empty) or not ($env.DOT_RUN_FILE | path exists) { return }
    # a test's runs stay out of the machine's journal
    if ($env.DOT_NO_JOURNAL? | is-not-empty) { return }

    run-records $env.DOT_RUN_FILE | where {|r| (rank $r.level) >= (rank INFO) } | each {|r|
        [
            $"MESSAGE=($r.msg | str replace --all "\n" ' ')"
            $"PRIORITY=(match $r.level { 'WARN' => 4, 'ERROR' => 3, 'PANIC' => 2, _ => 6 })"
            "SYSLOG_IDENTIFIER=dot"
            $"DOT_RUN=($r.run)"
            $"DOT_MODULE=($r.module? | default '')"
            $"DOT_TARGET=($r.target? | default '' | into string | str replace --all "\n" ' ')"
        ] | str join "\n" | ^logger --journald
    } | ignore
}
