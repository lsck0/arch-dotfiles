# Why something failed, as data and as one line; HINTS names each known failure class's fix for FAILURES lines.

use std/assert
use state.nu [dir-create cache-dir]
use online.nu [PORTMASTER_STOP]

const REPO = path self ../..
const STDERR_LINES = 3
# a JVM's frames and their elision follow the exception: as the last lines they would push out the cause itself
const STACK_FRAME = '^\s*(at \S+\(.*\)|\.\.\. \d+ more)\s*$'
# usrmerge: every bin dir is /usr/bin, which is where the files database lists them
const PACKAGE_BIN_DIR = "usr/bin/"
# by path: the command missing may be missing because PATH is bare
const PACMAN = "/usr/bin/pacman"
# DOT_PACMAN_SYNC_DIR names another (a test's seeded one); pacman is asked with its parent as dbpath
const PACMAN_SYNC_DIR = "/var/lib/pacman/sync"
const FILES_DB_GLOB = "*.files"
const OWNER_NONE = "-"
const OWNERS_CACHE = "command-owners"
const PACKAGE_UNKNOWN = "no package known"
# where link-commands puts a module's commands; one there but not found means PATH lacks the dir, not a package
const LINKED_DIR = ".local/bin"
export const LINKED_OFF_PATH = "linked in ~/.local/bin, which PATH lacks"
# pacman-filesdb-refresh.timer (base/pacman) downloads it; until then pacman -F finds nothing
export const FILES_DB_MISSING = "files db missing"
const COMMAND_WIDTH_MAX = 100
const GROUP_SUBJECTS_SHOWN = 6
const GROUP_DETAILS_SHOWN = 6
# not anchored: a step's error can follow output that ended without a newline
const ERROR_HEAD = 'Error: nu::'
# error make's own code: its message is the module's, its location the raise site, not the cause
const ERROR_MADE = 'nu::shell::error'
const ERROR_AT = '\[(?<file>[^\]\s]+):(?<line>\d+):(?<col>\d+)\]'
const ERROR_MESSAGE = '^\s*(?:x|\x{d7}) (?<message>.*)$'
# a message wrapped at the renderer's width goes on in gutter lines without a line number
const ERROR_MESSAGE_MORE = '^\s*[|\x{2502}] (?<more>.*)$'
# the plain renderer's `-- and the fancy one's box drawing, which a teed terminal run keeps (run.nu log-tee)
const ERROR_LABEL = '(?:`--|\x{2570}\x{2500}\x{2500}) (?<label>.*)$'
const ERROR_GUTTER = '[|\x{2502}]'
const NOT_FOUND = 'Command `(?<name>[^`]+)` not found'
const EXITED = 'exited with code (?<code>-?\d+)'
# setsid's word for an argv[0] that is not on PATH
const EXEC_MISSING = 'failed to execute (?<name>\S+): No such file or directory'
# the same line in any language: the words move, the prefix and setsid's ENOENT exit code do not
const EXEC_FAILED = '^setsid: (?<said>.*): [^:]+$'
const EXIT_EXEC_MISSING = 127
# a call on its source line: words and quoted strings up to a pipe, a closing bracket, a statement's end or a comment
const CALL = r#'^(?<call>(?:"(?:[^"\\]|\\.)*"|'[^']*'|`[^`]*`|[^"'`|})\];#])*)'#
const SOURCES_UNNAMED = [source "<commandline>"]
const FIX_SEP = "; fix: "
const LINE_FORM = '^(?<head>.*?)(?:: (?<text>.*?))?(?:' + $FIX_SEP + '(?<fix>.*))?$'
const MODULE_HEAD = '^(?<subject>[\w.-]+/[\w./-]+) (?<where>\w+/.+)$'
const SYSTEM_SUBJECT = "system layer"
export const PACKAGES_FIX = "dot apply --packages"
export const SYSTEM_FIX = "dot apply --system"
# gets a fail-closed machine on an untrusted network online
export const ONLINE_ESCAPE = "dot set --machine base/networkmanager.untrusted_policy firewall-only && dot apply --system"

const ROOT_PATH_DENIED = (r#'(?i)'?/(?:etc|usr|var|boot|opt|srv|root|run(?!/user/)|sys|proc)/[^\s:']*'?: '#
    + '(?:permission denied|operation not permitted)')
const ROOT_ASKED = ("I/O error: permission denied|must be run as root|run as root|a password is required|a terminal is required"
    + "|incorrect password attempt|interactive authentication required")

# Known failure classes, first match wins; a fix's <1> is the pattern's first capture, each its stand-in for a group.
export const HINTS = [
    [class pattern label each fix];
    [off-path '(\S+) not on PATH' "not on PATH" "" "run dot from a login shell, whose PATH has ~/.local/bin"]
    [missing '(\S+) not installed (\([^)]*\))' "not installed" "" $PACKAGES_FIX]
    # a bound as nushell renders a duration, its parts space-separated (1hr 30min)
    [timeout 'timed out after (\d[\w.]*(?: \d[\w.]*)*)' "timed out" "<bound>"
        "hung past its bound (<1>): dot log --trace shows the last output; a step that needs longer takes --timeout"]
    [refused 'returned error: (403|429)' "mirror refused" "" "the mirror refuses this address (<1>, a rate ban): wait, then dot apply --packages"]
    [dns '(?i)could not resolve(?: host)?|temporary failure in name resolution|name or service not known' "no DNS" ""
        ($"no DNS, maybe the kill switch \(fw-egress\) or portmaster \(`systemctl is-active portmaster`; ($PORTMASTER_STOP)\); "
            + $"to get online: ($ONLINE_ESCAPE)")]
    [unreachable '(?i)failed to connect to ([\w.-]+)' "remote unreachable" "<host>"
        "<1> did not answer (down, or the firewall): dot apply once it does"]
    [not-found 'target not found: (\S+)' "pacman targets not found" "<package>"
        "no repo has <1>: the mirror adds a new name with its weekly build (Sunday), else drop it from its module's packages"]
    [unsatisfied "unable to satisfy dependency '([^']+)'" "unsatisfiable dependencies" "<dependency>"
        "no repo has <1>: pin or drop the package needing it (l-dotfiles-add-package)"]
    [breaks r#'breaks dependency '([^']+)' required by (\S+)'# "upgrades breaking a dependency" "<dependency>"
        ("the upgrade drops <1>: declare <1> in the module of the package needing it, "
            + "or drop that package (l-dotfiles-add-package)")]
    [locked '\\0GITCRYPT|GITCRYPT|(?i)secrets? (?:are |is |stay |still )?locked' "secrets locked" "" "dot secrets unlock (YubiKey)"]
    [apparmor '(?i)apparmor="?denied' "apparmor denials" "" "journalctl -k -b -g 'apparmor=\"DENIED\"', then l-dotfiles-apparmor-profile"]
    [unit '(?i)job for (\S+) failed.*--user' "units failing to start" "<unit>" "journalctl --user -u <1> -b"]
    [unit '(?i)job for (\S+) failed|failed to start (\S+?):' "units failing to start" "<unit>" "journalctl -u <1> -b"]
    [root ($ROOT_PATH_DENIED + '|' + $ROOT_ASKED) "needs root" "" $SYSTEM_FIX]
]

def repo-relative [file: string]: nothing -> string {
    assert ($file != "") "repo-relative: a location without a file"
    let shown = if ($file | str starts-with $"($REPO)/") { $file | path relative-to $REPO } else { $file }
    assert (not ($shown | str starts-with $"($REPO)/")) $"repo-relative: ($shown) still names the checkout"
    $shown
}

def command-short []: string -> string {
    let line = $in | str replace --all --regex '\s+' ' ' | str trim
    let short = if ($line | str length) <= $COMMAND_WIDTH_MAX { $line } else { $"($line | str substring 0..<($COMMAND_WIDTH_MAX - 3))..." }
    assert (($short | str length) <= $COMMAND_WIDTH_MAX) $"command-short: ($short | str length) wide: ($short)"
    $short
}

def message-join [message: any, label: any]: nothing -> any {
    if $message == null or ($label | is-empty) { return $message }
    assert (($message | describe) == "string") $"message-join: ($message | to nuon) is no message"
    assert ($label !~ '\n') $"message-join: a label of more than one line: ($label)"
    $"($message | str trim --right --char '.'): ($label)"
}

# An argv as one shell-like line, a word with blanks or quotes single-quoted.
export def argv-text [argv: list<string>]: nothing -> string {
    assert ($argv | is-not-empty) "argv-text: no command to show"
    $argv | each {|w| if $w =~ `[\s'"]` or ($w | is-empty) { $"'($w | str replace --all "'" "'\\''")'" } else { $w } } | str join " "
}

def message-unwrap [rows: list<string>]: nothing -> any {
    let first = $rows | enumerate | where item =~ $ERROR_MESSAGE | get --optional 0
    if $first == null { return null }
    let more = $rows | skip ($first.index + 1) | take while { $in =~ $ERROR_MESSAGE_MORE } | parse --regex $ERROR_MESSAGE_MORE | get more
    let message = [($first.item | parse --regex $ERROR_MESSAGE | get 0.message)] ++ $more | each { str trim } | str join " "
    assert ($message !~ '\n') $"message-unwrap: more than a line: ($message)"
    $message
}

# A rendered nushell error: call, missing command, exit code, file:line, message, whether error make raised it.
def rendered-parse [colored: string]: nothing -> record {
    let rendered = $colored | ansi strip
    let rows = $rendered | lines
    assert ($rows | all { $in !~ '\n' }) "rendered-parse: a row of two lines"
    let at = $rendered | parse --regex $ERROR_AT | where file not-in $SOURCES_UNNAMED | get --optional 0
    let code = if $at == null { null } else {
        $rows | parse --regex ('^\s*' + $at.line + ' ' + $ERROR_GUTTER + ' (?<code>.*)$') | get --optional 0.code
    }

    let call = if $code == null { null } else {
        $code | str substring ([(($at.col | into int) - 1) 0] | math max).. | parse --regex $CALL | get 0.call
        | str trim | str trim --left --char '^' | if ($in | is-empty) { null } else { $in }
    }

    let exit_code = $rendered | parse --regex $EXITED | get --optional 0.code | if $in == null { null } else { into int }

    assert ($call != "") $"rendered-parse: an empty call from ($code | to nuon)"
    assert ($call == null or $at != null) $"rendered-parse: a call without its place: ($call)"
    assert ($exit_code != 0) $"rendered-parse: an error that exited 0: ($rendered)"

    {
        call: $call
        missing: ($rendered | parse --regex $NOT_FOUND | get --optional 0.name)
        exit_code: $exit_code
        at: (if $at == null { null } else { $"(repo-relative $at.file):($at.line)" })
        message: (message-unwrap $rows)
        label: ($rows | parse --regex $ERROR_LABEL | get --optional 0.label)
        made: ($rendered | str contains $ERROR_MADE)
    }
}

# The answers command-package keeps, each as "<command> <package>", emptied once a files database is newer than it.
def owners-cache [sync_dir: path]: nothing -> path {
    assert ($sync_dir | str starts-with "/") $"owners-cache: ($sync_dir) depends on the working directory"
    let cache = cache-dir $OWNERS_CACHE
    let databases = glob ($sync_dir | path join $FILES_DB_GLOB)
    # ls without a path would list the working directory
    assert ($databases | is-not-empty) $"owners-cache: no files database in ($sync_dir)"
    let refreshed = ls ...$databases | get modified | math max

    if not ($cache | path exists) or (ls $cache | get 0.modified) < $refreshed {
        dir-create ($cache | path dirname)
        "" | save --force $cache
    }
    assert ($cache | path exists) $"owners-cache: ($cache) was not made"

    $cache
}

# The repo package bringing a command, asked once per files db refresh (a query costs a second); null when none has it.
export def command-package [name: string]: nothing -> any {
    assert ($name != "") "command-package: a command without a name"
    assert ($FILES_DB_MISSING != $LINKED_OFF_PATH) "command-package: two answers read the same"
    if ($nu.home-dir | path join $LINKED_DIR ($name | path basename) | path exists) { return $LINKED_OFF_PATH }
    let sync_dir = $env.DOT_PACMAN_SYNC_DIR? | default $PACMAN_SYNC_DIR
    if (glob ($sync_dir | path join $FILES_DB_GLOB) | is-empty) { return $FILES_DB_MISSING }
    let command = $name | path basename
    assert ($command !~ '/') $"command-package: ($command) is a path, the cache holds names"
    # a cache that cannot be written (a read-only home, a full disk) costs the query, never the cause
    let cache = try { owners-cache $sync_dir } catch { null }

    let cached = if $cache != null {
        open --raw $cache | lines | parse "{command} {package}" | where command == $command | get --optional 0.package
    }

    let package = if $cached != null { $cached } else {
        let found = try { ^$PACMAN -Fq --dbpath ($sync_dir | path dirname) $"($PACKAGE_BIN_DIR)($command)" | complete } catch { {stdout: ""} }
        $found.stdout | lines | get --optional 0 | default $OWNER_NONE | split row "/" | last
    }

    if $cache != null and $cached == null { try { $"($command) ($package)\n" | save --append $cache } }
    assert ($package != "") $"command-package: no answer for ($command), not even ($OWNER_NONE)"
    if $package == $OWNER_NONE { null } else { $package }
}

def cause-make [message: string, command: any, name: any, exit_code: any, stderr: list<string>, at: any]: nothing -> record {
    let missing = $name != null
    assert ($name != "") $"cause-make: a missing command without its name: ($message)"
    assert (($stderr | length) <= $STDERR_LINES) $"cause-make: ($stderr | length) lines of stderr"
    assert (($exit_code | describe) in [int nothing]) $"cause-make: exit code ($exit_code | to nuon)"

    {
        message: $message
        command: $command
        name: $name
        exit_code: $exit_code
        missing: $missing
        package: (if $missing { command-package $name } else { null })
        stderr: $stderr
        at: $at
    }
}

# message: the error's own when there is one (the rendered one wraps at 80 columns), else the rendered or fallback.
def from-rendered [found: record, message: any, fallback: string, command: any, exit_code: any, stderr: list<string>]: nothing -> record {
    # an error make's text may quote a cause already: it is the message, never parsed again
    let external = not $found.made and ($found.missing != null or $found.exit_code != null or $exit_code != null)
    let message = message-join ($message | default $found.message | default $fallback) $found.label
    assert (($message | describe) == "string") $"from-rendered: no message, not even the fallback ($fallback)"

    if not $external {
        return (cause-make $message null null null $stderr (if $found.made { null } else { $found.at }))
    }

    let name = $found.missing
    let command = $found.call | default $name | default $command
    assert (not $found.made) $"from-rendered: a module's own message taken for a command's: ($message)"

    cause-make $message $command $name ($found.exit_code | default $exit_code) $stderr $found.at
}

# The cause of a caught nushell error ($e in a catch): an external call's command line, exit code or missing binary.
export def cause-from-error [err: record]: nothing -> record {
    assert ("msg" in $err) $"cause-from-error: no caught error, its columns are ($err | columns | str join ' ')"
    from-rendered (rendered-parse ($err.rendered? | default "")) $err.msg $err.msg null $err.exit_code? []
}

# The argv[0] setsid could not find, null when it ran; outside English, the first word setsid's line names on exit 127.
def exec-missing [command: string, exit_code: int, output: string]: nothing -> any {
    assert ($command != "") $"exec-missing: no command that exited ($exit_code)"
    let named = $output | parse --regex $EXEC_MISSING | get --optional 0.name
    if $named != null or $exit_code != $EXIT_EXEC_MISSING { return $named }
    let said = $output | lines | parse --regex $EXEC_FAILED | get --optional 0.said
    let first = $command | split row --regex '\s+' | get --optional 0 | default ""

    if $said != null and $first != "" and $first in ($said | split row --regex '\s+') { $first }
}

# The cause of a command's non-zero exit: a nushell error in its output names the call inside, else the command.
export def cause-from-output [command: string, exit_code: int, output: string]: nothing -> record {
    assert ($exit_code != 0) $"cause-from-output: ($command) did not fail"
    assert ($command != "") $"cause-from-output: no command that exited ($exit_code)"
    let rows = $output | lines
    let head = $rows | enumerate | where item =~ $ERROR_HEAD | get --optional 0
    let split = if $head == null { null } else { $head.item | parse --regex $"^\(?<lead>.*?\)\(?<rest>($ERROR_HEAD).*\)$" | first }
    let before = if $head == null { $rows } else { ($rows | first $head.index) ++ [$split.lead] }
    let stderr = $before | where ($it | str trim) != "" and $it !~ $STACK_FRAME | last $STDERR_LINES | each { str trim }

    if $head != null {
        let found = rendered-parse ([$split.rest] ++ ($rows | skip ($head.index + 1)) | str join "\n")
        return (from-rendered $found null $command $command null $stderr)
    }

    let missing = exec-missing $command $exit_code $output
    cause-make $"($command) exited ($exit_code)" $command $missing $exit_code (if $missing == null { $stderr } else { [] }) null
}

# One line: "<name> not installed (<package>)", "`<cmd>` exited <code>: <stderr>" or the message, then (at <where>).
export def cause-text [cause: record]: nothing -> string {
    assert (not $cause.missing or $cause.name != null) $"cause-text: a missing command without its name: ($cause | to nuon)"
    assert (($cause.at | describe) in [string nothing]) $"cause-text: at ($cause.at | to nuon)"
    let where = if $cause.at == null { "" } else { $" \(at ($cause.at)\)" }
    let stderr = if ($cause.stderr | is-empty) { "" } else { $": ($cause.stderr | str join ' / ')" }

    let text = if $cause.missing and $cause.package == $LINKED_OFF_PATH {
        $"($cause.name) not on PATH \(($LINKED_OFF_PATH)\)"
    } else if $cause.missing {
        $"($cause.name) not installed \(($cause.package | default $PACKAGE_UNKNOWN)\)"
    } else if $cause.exit_code != null and $cause.command != null {
        $"`($cause.command | command-short)` exited ($cause.exit_code)($stderr)"
    } else {
        $"($cause.message)($stderr)"
    }

    let line = $"($text)($where)" | str replace --all --regex '\s*\n\s*' ' / '
    assert ($line !~ '\n') $"cause-text: more than a line: ($line)"
    $line
}

# The first HINTS row matching text, <1> filled in: class, label, detail (the captures), fix and the group's fix.
export def cause-hint [text: string]: nothing -> any {
    for h in $HINTS {
        let m = $text | parse --regex $h.pattern | get --optional 0
        if $m == null { continue }
        let captures = $m | values | compact | where ($it | is-not-empty)
        let first = $captures | get --optional 0 | default ""
        assert (($captures | is-not-empty) or not ($h.fix | str contains "<1>")) $"cause-hint: the fix for ($h.class) names a capture"
        assert ($h.fix != "") $"cause-hint: ($h.class) without a fix"
        assert ($h.label != "") $"cause-hint: ($h.class) without a label, a group of its failures would read empty"

        return {
            class: $h.class
            label: $h.label
            detail: ($captures | str join " ")
            fix: ($h.fix | str replace --all "<1>" $first)
            fix_each: ($h.fix | str replace --all "<1>" $h.each)
        }
    }

    null
}

# A FAILURES line's "; fix: <fix>", empty without one.
def fix-suffix [fix: any]: nothing -> string {
    if $fix == null { return "" }
    assert ($fix != "") "fix-suffix: an empty fix, null stands for none"
    $"($FIX_SEP)($fix)"
}

# "<subject>[ <where>]: <cause>[; fix: <fix>]", the fix from HINTS unless --fix; a module's where is <verb>/<step>.
export def failure-line [subject: string, where: any, text: string, --fix: string]: nothing -> string {
    assert ($subject != "") $"failure-line: a failure of nothing: ($text)"
    # failure-parse ends the subject at the first ": "
    assert (not ($subject | str contains ": ")) $"failure-line: ($subject) reads back as another subject"
    let fix = $fix | default (cause-hint $text | get --optional fix)
    let head = if ($where | is-empty) { $subject } else { $"($subject) ($where)" }
    $"($head): ($text)(fix-suffix $fix)"
}

# A FAILURES line back into subject, where (null unless a module's), text and fix.
export def failure-parse [line: string]: nothing -> record {
    assert ($line !~ '\n') $"failure-parse: more than a line: ($line)"
    let p = $line | parse --regex $LINE_FORM | get 0
    let head = $p.head | parse --regex $MODULE_HEAD | get --optional 0

    {
        subject: ($head.subject? | default $p.head)
        where: $head.where?
        text: ($p.text | default "")
        fix: (if ($p.fix | is-empty) { null } else { $p.fix })
    }
}

# Whether a FAILURES line comes from the system layer: a module's system verb, or the layer's own line.
export def failure-is-system [line: string]: nothing -> bool {
    assert ($SYSTEM_SUBJECT !~ $MODULE_HEAD) $"failure-is-system: '($SYSTEM_SUBJECT)' reads as a module"
    let p = failure-parse $line
    ($p.where | default "" | str starts-with "system/") or ($p.subject | str starts-with $SYSTEM_SUBJECT)
}

# The first count_max names, then how many more there are.
export def names-shown [names: list<string>, count_max: int]: nothing -> string {
    assert ($count_max > 0) $"names-shown: no name shown of ($names | length)"
    let more = if ($names | length) > $count_max { $" +(($names | length) - $count_max) more" } else { "" }
    $"($names | first $count_max | str join ' ')($more)"
}

# FAILURES lines folded per failure class or identical text, in first-failed order; the system layer's wrapper last.
export def failures-group [lines: list<string>]: nothing -> list<string> {
    let parsed = $lines | where ($it | str trim) != "" | uniq | enumerate | each {|l|
        let p = failure-parse $l.item
        let hint = cause-hint $p.text
        # modules group with modules, a phase (the secrets unlock) with its own kind, a line with no text with itself
        let kind = if $p.where != null { "modules" } else { $p.subject }
        let key = if $hint != null { $"class ($hint.class) ($kind)" } else if ($p.text | is-empty) { $"line ($l.item)" } else {
            $"text ($p.text)($p.fix) ($kind)"
        }

        $p | merge {index: $l.index, line: $l.item, key: $key, hint: $hint, wrapper: ($p.subject | str starts-with $SYSTEM_SUBJECT)}
    }

    let groups = $parsed | group-by key | values | sort-by {|g| $g.0.index }
    assert (($groups | each { length } | append 0 | math sum) == ($parsed | length)) "failures-group: a line lost between the groups"

    let ordered = ($groups | where {|g| not ($g | all { $in.wrapper }) }) ++ ($groups | where {|g| $g | all { $in.wrapper } })
    assert (($ordered | length) == ($groups | length)) $"failures-group: ($ordered | length) of ($groups | length) groups in order"

    $ordered | each {|g|
        if ($g | length) == 1 { return $g.0.line }
        let subjects = $g.subject | uniq
        let noun = if ($g | all { $in.where != null }) { "modules" } else { "failures" }
        let hint = $g.0.hint

        let text = if $hint == null { $g.0.text } else {
            let details = $g.hint.detail | where ($it | is-not-empty) | uniq
            let more = if ($details | length) > $GROUP_DETAILS_SHOWN { ", ..." } else { "" }
            if ($details | is-empty) { $hint.label } else { $"($hint.label): ($details | first $GROUP_DETAILS_SHOWN | str join ', ')($more)" }
        }

        let fixes = $g.fix | compact | uniq
        let fix = if ($fixes | length) == 1 { $fixes.0 } else if $hint != null { $hint.fix_each } else { null }

        assert ($text != "" or $hint == null) $"failures-group: ($hint.label?) with no text"
        $"($g | length) ($noun) \((names-shown $subjects $GROUP_SUBJECTS_SHOWN)\): ($text)(fix-suffix $fix)"
    }
}
