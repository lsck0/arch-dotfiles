# The dot CLI's shared plumbing: job count, build identity, and the guarded run with its crash record.

use std/assert
use log.nu *
use cause.nu [cause-from-error cause-text]
use state.nu [save-atomic]
export use state.nu [flag]
export use reexec.nu [self-argv supervise state-lock-hold state-lock-during]

const REPO = path self ../..
const CRASH_LOG_LINES = 20
const THEME_LOCK = "theme.lock"
const THEME_LOCK_BUSY = "a theme switch is running"
const CRASH_FILE = "crash.json"
# wider than any row: the piped table is never wrapped or truncated
const ROWS_PIPED_WIDTH = 100_000
# crash-capture's: a failure, ctrl+c, a reader gone
const EXIT_CODES = [1 130 141]

# The words after the script in this process's argv: the command and its arguments as typed.
export def argv-words []: nothing -> list<string> {
    let argv = self-argv
    assert ($argv | is-not-empty) "argv-words: this process has no command line"
    $argv | skip 1 | skip while { $in | str starts-with "-" } | skip 1
}

# A command's rows: the table at a terminal, piped one unwrapped row a line so grep finds whole ids.
export def rows-out []: table -> any {
    let rows = $in
    if (is-terminal --stdout) { $rows } else { $rows | table --theme none --index false --width $ROWS_PIPED_WIDTH }
}

# Parallel jobs: DOTFILES_JOBS, else the cpu count.
export def jobs []: nothing -> int {
    let raw = $env.DOTFILES_JOBS? | default (sys cpu | length)
    let jobs = try { $raw | into int } catch { 0 }
    if $jobs < 1 { error make {msg: $"DOTFILES_JOBS=($raw) is not a positive number"} }
    $jobs
}

# The checkout's commit, whether it is dirty, and the nushell version.
export def build []: nothing -> record {
    # root's copy has no .git: complete keeps git's fatal line out of the run's output
    let rev = ^git -C $REPO rev-parse --short=12 HEAD | complete
    let head = if $rev.exit_code == 0 { $rev.stdout | str trim } else { "none" }
    assert ($head =~ '^([0-9a-f]{12,64}|none)$') $"build: git calls the commit '($head)'"
    assert ($REPO | str starts-with "/") $"build: git would read ($REPO) from the working directory"
    let status = ^git -C $REPO status --porcelain --ignore-submodules=all | complete
    let dirty = $status.exit_code == 0 and ($status.stdout | str trim | is-not-empty)

    {commit: $head, dirty: $dirty, nu: (version | get version)}
}

export def crash-file [runs: path]: nothing -> path {
    assert ($runs | str starts-with "/") $"crash-file: ($runs) depends on the working directory"
    assert (($runs | path basename) != $CRASH_FILE) $"crash-file: ($runs) is the crash file, not the runs' directory"
    $runs | path dirname | path join $CRASH_FILE
}

# A crash record, null without a readable one.
export def crash-read [file: path]: nothing -> any {
    assert ($file | str starts-with "/") $"crash-read: ($file) depends on the working directory"
    try { open --raw $file | from json } catch { null }
}

# Every unresolved crash in a record, newest first: the top-level one and the other commands' under `others`.
export def crash-list [record: any]: nothing -> list<record> {
    if $record == null { return [] }
    assert (($record | describe) =~ '^record') $"crash-list: a crash record is no ($record | describe)"
    [($record | reject --optional others)] ++ ($record.others? | default [])
}

# The record holding crashes (newest first): the newest at the top level, the rest under `others`; null for none.
def crash-record [crashes: list<record>]: nothing -> any {
    if ($crashes | is-empty) { return null }
    assert ("others" not-in $crashes.0) "crash-record: the newest crash holds others already, they would be lost"
    let rest = $crashes | skip 1
    assert ($rest | all { "others" not-in $in }) "crash-record: an older crash holds others, crash-list would not show them"
    let record = if ($rest | is-empty) { $crashes.0 } else { $crashes.0 | insert others $rest }
    assert ((crash-list $record | length) == ($crashes | length)) $"crash-record: ($crashes | length) crashes read back as another count"
    $record
}

def crash-save [file: path, crashes: list<record>]: nothing -> nothing {
    assert ($file | str starts-with "/") $"crash-save: ($file) depends on the working directory"
    assert (($file | path basename) == $CRASH_FILE) $"crash-save: ($file) would be overwritten, no ($CRASH_FILE)"
    let record = crash-record $crashes
    if $record == null { rm --force $file } else { $record | to json | save-atomic $file }
    assert (($file | path exists) == ($crashes | is-not-empty)) $"crash-save: ($crashes | length) crashes, but ($file) says otherwise"
}

# Whether a run of <name> that went through resolves crash c; a --read-only run resolves only a read-only crash.
def crash-resolves [c: record, name: string, read_only: bool]: nothing -> bool {
    assert ($name != "") "crash-resolves: a run of no command"
    $c.command? == $name and (not $read_only or ($c.read_only? | default false))
}

# Drops the crash of <name>: its run went through. Another command's unresolved crash stays.
export def crash-retire [name: string, --read-only]: nothing -> nothing {
    assert (($env.DOT_RUN_FILE? | default "") != "") $"crash-retire ($name): no run is open"
    assert ($env.DOT_RUN_FILE | str ends-with ".jsonl") $"crash-retire ($name): ($env.DOT_RUN_FILE) is no run file"
    let crash = crash-file ($env.DOT_RUN_FILE | path dirname)
    let crashes = crash-list (crash-read $crash)
    if ($crashes | any {|c| crash-resolves $c $name $read_only }) {
        crash-save $crash ($crashes | where {|c| not (crash-resolves $c $name $read_only) })
        let left = crash-list (crash-read $crash)
        assert (not ($left | any {|c| crash-resolves $c $name $read_only })) $"crash-retire ($name): its crash is still in ($crash)"
    }
}

# One logged run, crash.json on error until a later run goes through; --read-only, --background keep the last apply.
export def guarded [name: string, body: closure, --read-only, --background]: nothing -> any {
    assert ($name != "") "guarded: a run of no command"
    assert ($REPO | path join scripts dot.nu | path exists) $"guarded: ($REPO) is no checkout"
    if not $read_only { supervise }
    run-begin $name --read-only=($read_only or $background) | ignore
    assert (($env.DOT_RUN_FILE? | default "") != "") $"guarded ($name): run-begin opened no run file"
    assert (($env.DOT_RUN_ID? | default "") != "") $"guarded ($name): run-begin gave the run no id"
    let log = $env.DOT_RUN_FILE | path parse | get stem
    assert ($log == $env.DOT_RUN_ID) $"guarded ($name): the run ($env.DOT_RUN_ID) logs into ($log)"
    $env.DOTFILES = $REPO
    $env.LOG_TAG = "dot"

    try {
        let value = span $name {} $body
        crash-retire $name --read-only=$read_only
        $value
    } catch {|err|
        let code = (crash-capture $name $err --read-only=$read_only).code
        run-journal
        assert ($code in $EXIT_CODES) $"guarded ($name): a failed run would exit ($code)"
        exit $code
    }
}

# err as the crash of command name: an ERROR record for an error make, else a PANIC record and crash.json beside the
# run file. The exit code and the cause in one line, null for a reader gone or ctrl+c, which are no failure.
export def crash-capture [name: string, err: record, --read-only]: nothing -> record {
    assert ($name != "") "crash-capture: a crash of no command"
    assert ("debug" in $err) $"crash-capture ($name): no caught error, its columns are ($err | columns | str join ' ')"
    assert ("rendered" in $err) $"crash-capture ($name): an error nobody can show, its columns are ($err | columns | str join ' ')"
    assert ("msg" in $err) $"crash-capture ($name): an error without a message, its columns are ($err | columns | str join ' ')"
    if ($err.debug | str starts-with "LabeledError") {
        log-err $err.msg
        return {code: 1, text: $err.msg}
    }

    # the reader went away (`dot status | head`): nothing failed, so no crash record; 141 is a SIGPIPE exit
    if ($err.debug | str contains "BrokenPipe") { return {code: 141, text: null} }
    # ctrl+c is no crash: the supervisor logs the interrupt, nothing goes to crash.json
    if ($err.debug | str contains "Interrupted") { return {code: 130, text: null} }
    let crash = crash-file ($env.DOT_RUN_FILE | path dirname)
    let run = $env.DOT_RUN_FILE
    let tail = if ($run | path exists) { open --raw $run | lines | last $CRASH_LOG_LINES } else { [] }
    assert (($tail | length) <= $CRASH_LOG_LINES) $"crash-capture ($name): ($tail | length) log lines"
    let cause = cause-from-error $err
    let brief = if $cause.command != null or $cause.at != null or $cause.exit_code != null {
        cause-text $cause
    } else {
        error-brief $err.rendered --root $REPO
    }

    let record = {
        run: $env.DOT_RUN_ID
        command: $name
        read_only: $read_only
        error: $err.msg
        cause: $cause
        debug: ($err.debug | ansi strip)
        rendered: ($err.rendered | ansi strip)
        build: (build)
        log: $tail
    }

    # one file per layer: a crash of one command must not overwrite another's that is still unresolved
    crash-save $crash ([$record] ++ (crash-list (crash-read $crash) | where {|c| not (crash-resolves $c $name $read_only) }))
    log-record PANIC $"($brief); the full error is in ($crash)" {msg_detail: $err.msg, cause: $cause}
    # the crash is in the log by now
    assert ((crash-read $crash).run? == $env.DOT_RUN_ID) $"crash-capture ($name): ($crash) does not lead with this run"
    {code: 1, text: $brief}
}

# The variables agent harnesses (Claude Code, Gemini, Copilot) set in their shells; the shell rcs spell them too.
const AGENT_MARKERS = [CLAUDECODE AI_AGENT GEMINI_CLI COPILOT_CLI_BINARY_VERSION]

def agent-session []: nothing -> bool {
    assert ($AGENT_MARKERS | all { $in =~ '^[A-Z_]+$' }) $"agent-session: no variable's name in ($AGENT_MARKERS | str join ' ')"
    $AGENT_MARKERS | any {|name| $env | get --optional $name | is-not-empty }
}

# How this process reaches root: sudo at a seen terminal, else pkexec; an agent's terminal is unseen, so pkexec there.
export def root-runner []: nothing -> any {
    let seen_terminal = (is-terminal --stdin) and not (agent-session)
    let graphical = ($env.WAYLAND_DISPLAY? | is-not-empty) or ($env.DISPLAY? | is-not-empty)
    let runner = if $seen_terminal { "sudo" } else if $graphical and (which pkexec | is-not-empty) { "pkexec" } else { null }
    assert ($runner != "sudo" or not (agent-session)) "root-runner: sudo would ask at an agent's terminal, which nobody sees"
    $runner
}

# Held by writers of theme.nuon outside dot apply for their whole run; dot apply takes it for its theme pass alone
# (theme-lock-during), never across theme-init, whose switch takes it itself. After run.lock, never before.
export def theme-locked []: nothing -> nothing {
    state-lock-hold $THEME_LOCK $THEME_LOCK_BUSY
}

export def theme-lock-during [body: closure]: nothing -> any {
    assert (($env.DOT_LAYER? | default user) == user) "theme-lock-during: root themes nothing, its lock keeps nobody out"
    assert ($THEME_LOCK != "run.lock") "theme-lock-during: the run's own lock, which a part of it would let go"
    state-lock-during $THEME_LOCK $THEME_LOCK_BUSY $body
}
