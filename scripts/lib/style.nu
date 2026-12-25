# The countable rules of l-style, per language: line width, function length, assertions, and what a source may not name.
# style-lint takes path prefixes, so one area is checked alone.

use std/assert
use ../../platforms/homelab.nu [HOMELAB]

const REPO = path self ../..
export const LINE_COLUMNS_MAX = 150
export const FUNCTION_LINES_MAX = 100
export const ASSERTIONS_PER_FUNCTION = 2
const OWN_FILE = "scripts/lib/style.nu"
const SUBMODULE = "configs/secrets/"
const HOMELAB_FILE = "platforms/homelab.nu"
# the lab's own files: its values are what they hold
const LAB_ALLOWED = '^(platforms/homelab\.nu|FEATURES\.md|scripts/lib/homelab\.test\.nu)$'
# lab.json does not name these yet, and a nuon file could not import them
const LAB_UNPUBLISHED = [[file key]; [platforms/luca-notebook.options.nuon wake_router_tunnel]]
# runs before there is a checkout to take fetch.nu from
const ISO_DIR = "mirror/iso"
const FETCHER = "scripts/lib/fetch.nu"
# typed at the prompt, where a bare name is what I type
const INTERACTIVE = '(^|/)config/(aliases|config)\.nu$'

# How each language opens a function and states an assertion; an explicit error counts, as it stops on a broken fact.
const LANGUAGES = {
    nu: {
        function: '^\s*(?:export )?def (?:--\S+ )*(?<name>"[^"]+"|[^\s\[]+)'
        assertion: '\bassert\b|\berror make\b|(?:^|[{;|])\s*(?:die|fail) '
    }
    py: {function: '^\s*(?:async )?def (?<name>\w+)', assertion: '^\s*assert\b|^\s*raise\b'}
    lua: {function: '^\s*(?:local )?function (?<name>[\w.:]+)', assertion: '\bassert\(|\berror\('}
    js: {function: '^\s*(?:export )?(?:async )?function (?<name>\w+)', assertion: '\bconsole\.assert\(|\bassert\(|\bthrow new\b'}
    qml: {function: '^\s*function (?<name>\w+)', assertion: '\bconsole\.assert\(|\bthrow new\b'}
}
const PY_STRING = '(?s)"""(?<body>.*?)"""'
# another program's output, whose header says so: its generator owns the style
const GENERATED = "(?i)^(?://|#|--) generated .*don't edit"
const GENERATED_HEADER_LINES = 5
const WIDTH_ONLY = [sh ts]

# From FUNCTION_LINES_MAX lines on a function needs a reason; each of these reads top to bottom as one sequence.
export const LONG_ALLOWED = [
    [file name why];
    [configs/desktop/quickshell/config/plugins/bar/widgets/homelab-status.nu sample "one record, field by field, from one round of answers"]
    [configs/desktop/quickshell/config/plugins/settings/Settings.qml handleKey "the settings window's key map, one case per key"]
    [configs/desktop/quickshell/test/media-driver.py playback "one scripted session: each step works on the player the last one left"]
    [configs/desktop/quickshell/test/media-driver.py selection "one scripted session: each step works on the player the last one left"]
    [configs/desktop/tablet/scripts/tablet-driver.py run "the event loop: one device state its branches share, each event inside its latency budget"]
    [configs/programming/nvim/test/session.lua checks_run "one scripted editor session, in order"]
    [configs/programming/offload/worker.test.nu flow-cases "one job's life, in order, over one worker"]
    [scripts/lib/bootstrap.nu bootstrap-run "the install's stages in order, each needing the disk the last one left"]
    [scripts/lib/converge.nu plan-module "one case per kind of declaration, then per kind of orphan"]
    [scripts/lib/converge.nu apply-module "one case per kind of action, over one set of outcomes"]
    [scripts/lib/module.test.nu main "one table of cases over one scratch home"]
    [scripts/lib/modules.nu modules-graph "the graph's passes, each reading the last one's columns"]
    [scripts/lib/pipeline.nu pipeline-plan "the plan's passes over one set of modules"]
    [scripts/lib/pipeline.nu pipeline-apply "the scheduler: one loop over jobs, locks and results it alone holds"]
    [scripts/lib/run.nu install-user "the user layer's install, in order"]
    [scripts/lib/stage.nu stage-run "one boot of the chain, in order: a stop anywhere must leave the next boot armed"]
    [scripts/lib/system.test.nu check "one table of cases over one scratch root"]
]

# A comparison that lets a named login or machine through; what it may do is a platform fact, a capability or an option.
export const NAME_GATES = [
    [pattern why];
    ['\bwhoami\b' "whoami: gate on a machine fact or profile-has, never on a login"]
    ['\$env\.USER\s*(?:==|!=|in\b|not-in\b)' "a login compared: gate on profile-has"]
    ['hostname\)?\s*(?:==|!=)\s*["''](?!["''])' "a host name compared with a literal: gate on platform-has"]
]
# a download to a file: a probe's body goes to /dev/null
export const BARE_DOWNLOAD = '\b(?:curl|wget)\b(?=.*(?:\s-[a-zA-Z]*[oO]\s?|\s--output[ =]|\s--remote-name))(?!.*(?:-[a-zA-Z]*o|--output) ?/dev/null)'
# the class keeps each marker from matching this line
export const ATTRIBUTION = '(?i)co-author[e]d-by:|generated wit[h] \[?(?:claude|chatgpt|copilot)|claude-sessio[n]:'
# `a && b` as a statement goes on when a fails, even under set -e; a test in front makes it a condition
const AND_LIST = '^(?!\s*(?:#|if\b|elif\b|while\b|until\b|\[|\(\(|!|\}|\)|&&))[^#]*\s&&(?:\s|$)'

const AWK_PROGRAM = "(?s)\\bawk\\b[^'\n]*'(?<program>[^']*)'"

export def language-of [file: string]: nothing -> string {
    assert ($file != "") "language-of: no file"
    let language = $file | path parse | get extension
    assert ($language !~ '/') $"language-of: ($file) gave ($language)"
    $language
}

# Each function of text, its first line and its length: to the next line at its own indent that closes it.
export def functions-find [text: string, language: string]: nothing -> table<name: string, line: int, length: int> {
    assert ($language in $LANGUAGES) $"functions-find: no language ($language)"
    let opens = $LANGUAGES | get $language | get function
    # a python string's text may stand left of its function's indent: pushed right, it never ends the function
    let strings = if $language == py { $text | parse --regex $PY_STRING | get body | where $it =~ "\n" } else { [] }
    let pushed = {|body: string| $body | str replace --all "\n" $"\n('' | fill --width 40)" }
    let lines = $strings | reduce --fold $text {|body, rest| $rest | str replace $body (do $pushed $body) } | lines
    let indent = {|line: string| ($line | str length) - ($line | str trim --left | str length) }

    let found = $lines | enumerate | where $it.item =~ $opens | each {|l|
        let depth = do $indent $l.item
        let body = $lines | skip ($l.index + 1)
            | take while {|n| ($n | str trim) == "" or (do $indent $n) > $depth or ($n | str trim | str starts-with "]") }
        let name = $l.item | parse --regex $opens | get 0.name | str trim --char '"'
        {name: $name, line: ($l.index + 1), length: ([(($body | length) + 2) (($lines | length) - $l.index)] | math min)}
    }

    assert ($found | all {|f| $f.line + $f.length - 1 <= ($lines | length) }) "functions-find: a function past the end of its file"
    $found
}

export def assertions-count [text: string, language: string]: nothing -> int {
    assert ($language in $LANGUAGES) $"assertions-count: no language ($language)"
    let stated = $LANGUAGES | get $language | get assertion
    let comment = if $language in [nu py] { "#" } else if $language == "lua" { "--" } else { "//" }

    let count = $text | lines | where {|l| not ($l | str trim --left | str starts-with $comment) and $l =~ $stated }
        | where {|l| $l !~ '^\s*use std/assert' and $l !~ '^import ' } | length
    assert ($count <= ($text | lines | length)) "assertions-count: more assertions than lines"
    $count
}

def lines-long [file: string, text: string]: nothing -> list<string> {
    # a decoded text only: bytes would count an umlaut twice
    assert (($text | describe) == "string") $"lines-long: ($file) came as ($text | describe)"
    assert ($LINE_COLUMNS_MAX > 0) "lines-long: every line would be too long"
    $text | lines | enumerate | where {|l| ($l.item | str length --grapheme-clusters) > $LINE_COLUMNS_MAX }
    | each {|l| $"($file):($l.index + 1): ($l.item | str length --grapheme-clusters) columns, at most ($LINE_COLUMNS_MAX)" }
}

def functions-long [file: string, functions: table]: nothing -> list<string> {
    assert ($LONG_ALLOWED | all { $in.why != "" }) "functions-long: LONG_ALLOWED lets a function through without a reason"
    assert ($functions | all { $in.length > 0 }) $"functions-long: a function without a line in ($file)"
    $functions | where length >= $FUNCTION_LINES_MAX
    | where {|f| $LONG_ALLOWED | where file == $file and name == $f.name | is-empty }
    | each {|f| $"($file):($f.line): ($f.name) has ($f.length) lines: split off a real step, or name it in LONG_ALLOWED with its reason" }
}

# What one file breaks, one line each.
export def style-find [file: string, text: string]: nothing -> list<string> {
    assert (not ($file | str starts-with "/")) $"style-find: ($file) is not relative to the repo"
    if ($text | lines | first $GENERATED_HEADER_LINES | any { $in =~ $GENERATED }) { return [] }
    let language = language-of $file
    let wide = if $language in ($LANGUAGES | columns) or $language in $WIDTH_ONLY { lines-long $file $text } else { [] }
    if $language not-in ($LANGUAGES | columns) { return $wide }

    let functions = functions-find $text $language
    let wanted = ($functions | length) * $ASSERTIONS_PER_FUNCTION
    let stated = assertions-count $text $language
    assert equal ($functions | get line | uniq) ($functions | get line) $"style-find: a function of ($file) counted twice"
    let short = if $stated >= $wanted { [] } else {
        [$"($file): ($stated) assertions for ($functions | length) functions, wants ($wanted)"]
    }

    $wide ++ (functions-long $file $functions) ++ $short
}

# The lab's addresses, as a regex: every subnet's prefix and each single host.
def lab-pattern []: nothing -> string {
    let prefixes = $HOMELAB.subnets | each { split row "/" | first | split row "." | drop | str join '\.' | $in + '\.(?!0/8)\d' }
    assert ($prefixes | is-not-empty) "lab-pattern: the lab has no subnets"
    assert ($HOMELAB.router =~ '^\d+(\.\d+){3}$') $"lab-pattern: the router is ($HOMELAB.router), no address"
    let hosts = [$HOMELAB.router $HOMELAB.hypervisor] | each { str replace --all "." '\.' }
    '(?<![\d.])(?:' + ($prefixes ++ $hosts | str join "|") + ')'
}

# What a line of the repo may not hold, over git's files under paths.
def lint-named [paths: list<string>]: nothing -> list<string> {
    # without a path git grep reads the whole tree, a pattern of "" matches all of it
    assert ($paths | is-not-empty) "lint-named: no path"
    assert ($NAME_GATES | all { $in.pattern != "" and $in.why != "" }) "lint-named: a gate without a pattern or a reason"
    let grep = {|pattern: string, spec: list<string>|
        let run = ^git -C $REPO grep --untracked -I -n -P $pattern -- ...$paths ...$spec $":!($SUBMODULE)" | complete
        assert ($run.exit_code in [0 1]) $"git grep: ($run.stderr | str trim)"
        $run.stdout | lines | parse --regex '^(?<file>[^:]+):(?<n>\d+):(?<line>.*)$' | where $it.line !~ '^\s*(#|//|--)'
    }

    let gates = $NAME_GATES | each {|g|
        do $grep $g.pattern [':!*.md' ':!*.test.nu' $":!($OWN_FILE)"] | each {|h| $"($h.file):($h.n): ($g.why)" }
    } | flatten
    let lab = do $grep (lab-pattern) [] | where $it.file !~ $LAB_ALLOWED and $it.file !~ '\.test\.nu$'
        | where {|h| not ($LAB_UNPUBLISHED | any {|u| $h.file == $u.file and ($h.line | str contains $"($u.key):") }) }
        | each {|h| $"($h.file):($h.n): a lab address, read it from ($HOMELAB_FILE)" }
    let downloads = do $grep $BARE_DOWNLOAD [':!*.md' ':!*.test.nu' ':!*/test/*' $":!($FETCHER)" $":!($ISO_DIR)" $":!($OWN_FILE)"]
        | each {|h| $"($h.file):($h.n): a bare download, use fetch-file or ($FETCHER)" }
    let attributed = do $grep $ATTRIBUTION [':!configs/programming/agent-rules/config/MACHINE.md']
        | each {|h| $"($h.file):($h.n): AI attribution" }

    $gates ++ $lab ++ $downloads ++ $attributed
}

# The lines of a set -e script whose failing command an && list hides.
export def and-lists-find [text: string]: nothing -> list<int> {
    if $text !~ '(?m)^\s*set -[a-z]*e' { return [] }
    # an awk program's && is awk's
    let awk = $text | parse --regex $AWK_PROGRAM | get program
    let lines = $awk | reduce --fold $text {|program, rest| $rest | str replace $program ($program | str replace --all "&&" "") } | lines
    # the findings carry line numbers of the text as it stands
    assert equal ($lines | length) ($text | lines | length) "and-lists-find: taking awk's && out moved the lines"
    let found = $lines | enumerate | where {|l| $l.item =~ $AND_LIST and $l.item !~ '\|\|' and $l.item !~ '\$\([^)]*&&[^)]*\)?' }
        | each { $in.index + 1 }
    assert (($found | length) <= ($lines | length)) "and-lists-find: more hits than lines"
    $found
}

# The bare words of a nu file that no builtin, definition or import answers: nu runs each as an external, there or not.
# exported holds the repo's names, for the star import whose computed path ast cannot follow.
export def undefined-find [file: path, exported: list<string>]: nothing -> table<name: string, line: int> {
    assert ($file | path exists) $"undefined-find: no ($file)"
    let text = open --raw $file | into string
    let bytes = $text | into binary
    let named = $text | parse --regex '(?s)\buse\s+(?:\([^\[]*?\)|\S+)\s+\[(?<names>[^\]]*)\]' | get names
        | each { split row --regex '[\s,"]+' } | flatten
    let modules = $text | parse --regex '(?m)^\s*use (?:\S*/)?(?<stem>[\w-]+)(?:\.nu)?\s*$' | get stem
    let named = $named ++ $modules
    let known = if $text =~ '(?m)^\s*(?:export )?use .*\*\s*$' { $named ++ $exported } else { $named }

    let tokens = do { cd ($file | path dirname); ast --flatten --json $text | from json }
    assert ($tokens | is-not-empty) $"undefined-find: ($file) does not parse"
    $tokens | where shape == shape_external and content not-in $known
    | where {|t| $t.span.start == 0 or ($bytes | bytes at ($t.span.start - 1)..($t.span.start - 1)) != ("^" | into binary) }
    | each {|t| {name: $t.content, line: ($bytes | bytes at 0..<($t.span.start) | decode utf-8 | split row "\n" | length)} }
}

def lint-undefined [files: list<string>]: nothing -> list<string> {
    let nu_files = $files | where {|f| (language-of $f) == nu and $f !~ $INTERACTIVE }
    let exported = ^git -C $REPO grep --untracked -h -o -P '^export (def|alias|extern) (--\S+ )*("[^"]+"|[^\s\[]+)' -- '*.nu' | lines
        | each { split row " " | last | str trim --char '"' }
    assert ($exported | is-not-empty) "lint-undefined: git grep found no exported name"

    assert ($exported | all { $in !~ '\s*\[' }) "lint-undefined: a name still carries its signature"

    $nu_files | par-each --keep-order {|f|
        undefined-find ($REPO | path join $f) $exported
            | each {|u| $"($f):($u.line): ($u.name) is no command nu knows: define it, or write ^($u.name) for the program" }
    } | flatten
}

def lint-and-lists [files: list<string>]: nothing -> list<string> {
    assert ($files | is-not-empty) "lint-and-lists: no file to read"
    assert ($files | all { not ($in | str starts-with "/") }) "lint-and-lists: a file is not relative to the repo"
    $files | where (language-of $it) == sh | each {|f|
        and-lists-find (open --raw ($REPO | path join $f))
            | each {|n| $"($f):($n): `a && b` as a statement hides a failing a from set -e: two lines, or an if" }
    } | flatten
}

# Every finding under paths, or of the whole repo.
export def style-lint [paths: list<string> = []]: nothing -> list<string> {
    let specs = if ($paths | is-empty) { ["."] } else { $paths }
    let files = ^git -C $REPO ls-files --cached --others --exclude-standard -- ...$specs $":!($SUBMODULE)" | lines
        | where {|f| $REPO | path join $f | path exists }
    assert ($files | is-not-empty) $"style-lint: no file under ($specs | str join ' ')"

    assert ($files | all { not ($in | str starts-with $SUBMODULE) }) "style-lint: it would read the private submodule"

    let stale = $LONG_ALLOWED | where {|l| not ($REPO | path join $l.file | path exists) }
        | each {|l| $"scripts/lib/style.nu: LONG_ALLOWED names ($l.file), which is gone" }
    let counted = $files | where {|f| (language-of $f) in (($LANGUAGES | columns) ++ $WIDTH_ONLY) }
        | par-each --keep-order {|f| style-find $f (open --raw ($REPO | path join $f) | into string) } | flatten

    $stale ++ $counted ++ (lint-named $specs) ++ (lint-undefined $files) ++ (lint-and-lists $files)
}

def main [...paths: path]: nothing -> nothing {
    let missing = $paths | where not ($it | path exists)
    if ($missing | is-not-empty) { error make {msg: $"style: no such path: ($missing | str join ' ')"} }
    let found = style-lint ($paths | each { path expand | path relative-to $REPO })
    assert ($found | all { $in != "" }) "style: a finding without a text"
    $found | each { print $in } | ignore
    print --stderr $"($found | length) findings"
    if ($found | is-not-empty) { exit 1 }
}
