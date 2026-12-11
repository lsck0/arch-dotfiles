# The dot CLI's shared plumbing: job count, build identity, and the guarded run with its crash record.

use log.nu *
use cause.nu [cause-from-error cause-text]
use state.nu [state-dir]
export use reexec.nu [self-argv supervise locks-held state-lock-hold]

const REPO = path self ../..
const CRASH_LOG_LINES = 20
const CRASH_FILE = "crash.json"
# wider than any row: the piped table is never wrapped or truncated
const ROWS_PIPED_WIDTH = 100_000

# The words after the script in this process's argv: the command and its arguments as typed.
export def argv-words []: nothing -> list<string> {
    self-argv | skip 1 | skip while { $in | str starts-with "-" } | skip 1
}

# A switch as the argv it was given: [--name] when on.
export def flag [name: string, on: bool]: nothing -> list<string> {
    if $on { [$"--($name)"] } else { [] }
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
    let status = ^git -C $REPO status --porcelain --ignore-submodules=all | complete
    let dirty = $status.exit_code == 0 and ($status.stdout | str trim | is-not-empty)

    {commit: $head, dirty: $dirty, nu: (version | get version)}
}

# The crash record next to a runs dir.
export def crash-file [runs: path]: nothing -> path {
    $runs | path dirname | path join $CRASH_FILE
}

# A crash record, null without a readable one.
export def crash-read [file: path]: nothing -> any {
    try { open --raw $file | from json } catch { null }
}

# Every unresolved crash in a record, newest first: the top-level one and the other commands' under `others`.
export def crash-list [record: any]: nothing -> list<record> {
    if $record == null { return [] }
    [($record | reject --optional others)] ++ ($record.others? | default [])
}

# The record holding crashes (newest first): the newest at the top level, the rest under `others`; null for none.
def crash-record [crashes: list<record>]: nothing -> any {
    if ($crashes | is-empty) { return null }
    let rest = $crashes | skip 1
    if ($rest | is-empty) { $crashes.0 } else { $crashes.0 | insert others $rest }
}

def crash-save [file: path, crashes: list<record>]: nothing -> nothing {
    let record = crash-record $crashes
    if $record == null { rm --force $file } else { $record | to json | save --force $file }
}

# Whether a run of <name> that went through resolves crash c; a --read-only run resolves only a read-only crash.
def crash-resolves [c: record, name: string, read_only: bool]: nothing -> bool {
    $c.command? == $name and (not $read_only or ($c.read_only? | default false))
}

# Drops the crash of <name>: its run went through. Another command's unresolved crash stays.
export def crash-retire [name: string, --read-only]: nothing -> nothing {
    let crash = crash-file ($env.DOT_RUN_FILE | path dirname)
    let crashes = crash-list (crash-read $crash)
    if ($crashes | any {|c| crash-resolves $c $name $read_only }) { crash-save $crash ($crashes | where {|c| not (crash-resolves $c $name $read_only) }) }
}

# One logged run, crash.json on error until a later run goes through; --read-only, --background keep the last apply.
export def guarded [name: string, body: closure, --read-only, --background]: nothing -> any {
    if not $read_only { supervise }
    run-begin $name --read-only=($read_only or $background) | ignore
    $env.DOTFILES = $REPO
    $env.LOG_TAG = "dot"

    try {
        let value = span $name {} $body
        crash-retire $name --read-only=$read_only
        $value
    } catch {|err|
        let code = (crash-capture $name $err --read-only=$read_only).code
        run-journal
        exit $code
    }
}

# err as the crash of command name: an ERROR record for an error make, else a PANIC record and crash.json beside the
# run file. The exit code and the cause in one line, null for a reader gone or ctrl+c, which are no failure.
export def crash-capture [name: string, err: record, --read-only]: nothing -> record {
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
    let cause = cause-from-error $err
    let brief = if $cause.command != null or $cause.at != null or $cause.exit_code != null { cause-text $cause } else { error-brief $err.rendered --root $REPO }
    let record = {run: $env.DOT_RUN_ID, command: $name, read_only: $read_only, error: $err.msg, cause: $cause, debug: ($err.debug | ansi strip), rendered: ($err.rendered | ansi strip), build: (build), log: $tail}

    # one file per layer: a crash of one command must not overwrite another's that is still unresolved
    crash-save $crash ([$record] ++ (crash-list (crash-read $crash) | where {|c| not (crash-resolves $c $name $read_only) }))
    log-record PANIC $"($brief); the full error is in ($crash)" {msg_detail: $err.msg, cause: $cause}
    {code: 1, text: $brief}
}

# The variables agent harnesses (Claude Code, Gemini, Copilot) set in their shells; the shell rcs spell them too.
const AGENT_MARKERS = [CLAUDECODE AI_AGENT GEMINI_CLI COPILOT_CLI_BINARY_VERSION]

def agent-session []: nothing -> bool {
    $AGENT_MARKERS | any {|name| $env | get --optional $name | is-not-empty }
}

# How this process reaches root: sudo at a seen terminal, else pkexec; an agent's terminal is unseen, so pkexec there.
export def root-runner []: nothing -> any {
    let seen_terminal = (is-terminal --stdin) and not (agent-session)
    let graphical = ($env.WAYLAND_DISPLAY? | is-not-empty) or ($env.DISPLAY? | is-not-empty)
    if $seen_terminal { "sudo" } else if $graphical and (which pkexec | is-not-empty) { "pkexec" } else { null }
}

# Held by writers of theme.nuon outside dot apply; taken after run.lock, never before, and never by dot apply.
export def theme-locked []: nothing -> nothing {
    state-lock-hold theme.lock "a theme switch is running"
}
