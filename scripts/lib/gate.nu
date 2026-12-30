# Static gates behind dot test lint, check and fmt.

use std/assert
use ../../configs/core/wallust/scripts/palette.nu
use platform.nu [platform-errors platform-files]
use modules.nu [VERBS HOOKS DEPENDENCY_UNORDERED dependency-lines names-read modules-graph modules-discover ROOT_MODULES SECRETS_DATA SECRETS_GROUP]
use options.nu [options-resolve options-files options-owner]
use pipeline.nu [pipeline-load]
use cli.nu [jobs]
use state.nu [dir-create tmp-dir-run]
use proc.nu [succeeds]
use style.nu [style-lint]

const REPO = path self ../..
const SUDO = '\bsudo\b'
const NU_USER_FACT = '(profile-has|profile-load|owner-unlocked|\bxdg (?:config|data|cache|state)\b|\$nu\.home-dir|\$env\.HOME\b|\$env\.USER\b|~/)'
const QUOTED = r#''[^']*'|"(?:[^"\\]|\\.)*"'#
# the folder root itself (syncthing needs it) and .stignore (per device) are not writes into it
const SYNC_PATH = '(?:\$\{?HOME\}?|~|%h)/sync(?<tail>[^\w].*|$)'
const SYNC_WRITE = '(^|[^\w-])(mkdir|touch|cp|mv|install|tee|rm|ln|unzip|tar|curl|wget)([^\w-]|$)|--mkdir|>'
const FMT_DIR = path self ../../configs/programming/formatting/config
# templates carry @placeholders@, so no formatter or walk-based lint reads them
const WALK_EXCLUDE = "configs/core/wallust/config/templates/"
const SUBMODULE = "configs/secrets"
const QMLLINT = "/usr/lib/qt6/bin/qmllint"
const TEST_TMP = "/tmp"
const QML_DIR = "/usr/lib/qt6/qml"
# one qmllint works through its files on one core, but every further process loads the imported modules again
const QMLLINT_CHUNK = 25
const PALETTE_NU = "configs/core/wallust/scripts/palette.nu"
const PALETTE_JS = "configs/desktop/quickshell/config/Commons/Palette.js"
const PALETTE_THEMES = [ayu-dark gruvbox-light]
const PALETTE_TIMEOUT_S = 20
# nushell's string forms, backtick included: a # inside one starts no comment
const NU_QUOTED = r#''[^']*'|"(?:[^"\\]|\\.)*"|`[^`]*`'#
const FAIL_CLOSED_CONST = '(?m)^\s*(?:export )?const (?<name>[A-Z][A-Z0-9_]*) = ["'']?(?<value>/?[\w./+-]+)["'']?\s*$'
# A fail-closed unit, the binary whose absence must never switch it off, and the escape route that fetches it.
export const FAIL_CLOSED = [
    [unit gate file escape];
    [fw-egress.service tor configs/base/pacman/config/pacman.conf '(?m)^DownloadUser\s*=\s*alpm\s*$']
    [fw-egress.service tor configs/base/nftables/services/fw-egress.service '(?m)^ExecStart=/usr/local/bin/fw-load egress\s*$']
    [fw-egress.service tor configs/base/nftables/scripts/fw-load.sh '(?m)^\s*escape_uid fetch_uid alpm\s*$']
    [fw-egress.service tor configs/base/nftables/config/fw-egress.nft '(?m)^\s*meta skuid @fetch_uid tcp dport \{ 80, 443 \} accept\s*$']
    [fw-egress.service tor configs/base/resolved/config/resolved.conf '(?m)^DNSOverTLS=yes\s*$']
    [fw-egress.service tor configs/base/nftables/scripts/fw-load.sh '(?m)^\s*escape_uid resolver_uid systemd-resolve\s*$']
    [fw-egress.service tor configs/base/nftables/config/fw-egress.nft '(?m)^\s*meta skuid @resolver_uid tcp dport 853 accept\s*$']
]
const FAIL_CLOSED_OFF = '\bunit-(disable|mask)\b|\bsystemctl\b.*\b(stop|disable|mask|kill)\b'
const FAIL_CLOSED_LIST = '(?m)^\s*(?:export )?const (?<name>[A-Z][A-Z0-9_]*) = \[(?<values>[^\]\n]*)\]\s*$'
const FAIL_CLOSED_LET = '(?m)^\s*(?:let|mut) (?<name>[a-z_][a-z0-9_-]*)\s*=\s*(?<value>.*)$'

def rel [path: path]: nothing -> string {
    assert ($path | str starts-with $"($REPO)/") $"rel: ($path) is outside ($REPO)"
    $path | path relative-to $REPO
}

def code-lines [file: path]: nothing -> table<n: int, line: string> {
    assert ($file | str starts-with "/") $"code-lines: ($file) depends on the working directory"
    assert (($file | path type) == file) $"code-lines: ($file) is no file, its rules would check nothing"
    open --raw $file | lines | enumerate
        | where not ($it.item | str trim --left | str starts-with "#") | each {|l| {n: ($l.index + 1), line: $l.item} }
}

def unquote [line: string, keep: closure]: nothing -> string {
    let bare = $line | parse --regex $"\(?<q>($QUOTED)\)" | get q
        | reduce --fold $line {|q, acc| if (do $keep $q) { $acc } else { $acc | str replace $q "''" } }
    assert (($bare | str length) <= ($line | str length)) $"unquote: text without its strings grew: ($bare)"
    $bare
}

# root's files git tracks, relative; --untracked adds the untracked ones it does not ignore.
def tracked-files [root: path, --untracked]: nothing -> list<string> {
    assert ($root | str starts-with "/") $"tracked-files: ($root) depends on the working directory"
    let flags = if $untracked { [--cached --others --exclude-standard] } else { [] }
    let files = ^git -C $root ls-files -z ...$flags | split row (char nul) | where $it != ""
    assert ($files | is-not-empty) $"tracked-files: git tracks nothing in ($root), every rule would pass"
    $files
}

def walk []: nothing -> list<path> {
    let tracked = tracked-files $REPO --untracked
    assert ($tracked | any { str starts-with $WALK_EXCLUDE }) $"walk: spares nothing under ($WALK_EXCLUDE), did the templates move?"
    let files = $tracked | where not ($it | str starts-with $WALK_EXCLUDE) | each {|f| $REPO | path join $f }
        | where {|p| ($p | path type) == "file" }
    assert ($files | is-not-empty) $"walk: no file in ($REPO), every tool would pass"
    $files
}

# The secrets submodule's plaintext (skills, owner modules), never its keys/ or state/; empty where it is not checked out.
def walk-secrets []: nothing -> list<path> {
    let root = $REPO | path join $SUBMODULE
    if not ($root | path join .git | path exists) { return [] }
    let plain = tracked-files $root --untracked
        | where {|f| not ($f | str starts-with "keys/") and not ($f | str starts-with "state/") }
        | each {|f| $root | path join $f } | where {|p| ($p | path type) == "file" }
    assert ($plain | all {|p| $"($SUBMODULE)/keys/" not-in $p }) "walk-secrets: hands a key file to the linters"
    assert ($plain | all {|p| $"($SUBMODULE)/state/" not-in $p }) "walk-secrets: hands app state to the linters"
    $plain
}

# What a module dir (or a dir of sibling modules) holds at its top; tms and herdr read their create files from it.
const LAYOUT_FILES = [mod.nu AGENTS.md README.md dependencies.txt .gitignore .herdr-create .tms-create]
const LAYOUT_DIRS = [config services scripts test]
# the skills module's top holds one dir per skill, each in the agent skill layout: every harness links them by name
# (skills-link) and the homelab bundles configs/secrets/skills/*/SKILL.md, so they stay where those readers look
const LAYOUT_SKILLS = {module: "secrets/skills", prefix: "l-"}
const UNIT_EXT = '\.(service|timer|socket|path|target|mount|automount|slice)$'

def lint-layout []: nothing -> list<string> {
    let configs = $REPO | path join configs

    # a deletion not yet staged is still listed: only files on disk have a shape to check
    let public = tracked-files $configs | where not ($it | str starts-with $"($SECRETS_GROUP)/")
        | where {|f| $configs | path join $f | path exists }
    # the owner's modules in the submodule keep the same shape; its keys/ and state/ are data, not modules
    let tracked = $public ++ (walk-secrets | each { path relative-to $configs })

    # every dir with a mod.nu, and every dir between a group and a nested module
    let modules = $tracked | where ($it | path basename) == "mod.nu" | each { path dirname }
    assert ($modules | is-not-empty) $"lint-layout: no module under ($configs)"
    let homes = $modules | each {|m|
        $m | path split | drop | skip 1 | enumerate | each {|p| $m | path split | first ($p.index + 2) | path join }
    } | flatten
    let dirs = $modules ++ $homes | uniq
    let above = $dirs | where { ($in | path split | length) < 2 }
    assert ($above | is-empty) $"lint-layout: a group taken for a module, its modules would be strays: ($above | str join ' ')"

    assert ($LAYOUT_SKILLS.module in $dirs or ($tracked | where $it =~ $"^($SECRETS_GROUP)/" | is-empty)) (
        $"lint-layout: ($LAYOUT_SKILLS.module) is no module, its exception excuses nothing"
    )

    $tracked | each {|f|
        let home = $dirs | where {|d| $f | str starts-with $"($d)/" } | sort-by { str length } | last
        if $home == null { return null }
        let top = $f | path relative-to $home | path split | first
        let is_file = ($f | path relative-to $home | path split | length) == 1

        let ok = if $is_file {
            $top in $LAYOUT_FILES or ($top | str ends-with ".test.nu")
        } else {
            let skill = $home == $LAYOUT_SKILLS.module and ($top | str starts-with $LAYOUT_SKILLS.prefix)
            $top in $LAYOUT_DIRS or ($"($home)/($top)" in $dirs) or $skill
        }

        if not $ok { return $"configs/($f): outside the module layout, belongs under config/, services/, scripts/ or test/" }
        # a D-Bus activation file shares the .service suffix and is config the session bus reads
        let dbus = ($f | str ends-with ".service") and (open --raw ($configs | path join $f) | str starts-with "[D-BUS Service]")
        if $top == "config" and ($f =~ $UNIT_EXT) and not $dbus { return $"configs/($f): a systemd unit, belongs under services/" }
        null
    } | compact | uniq
}

def lint-modules []: nothing -> list<string> {
    let configs = $REPO | path join configs
    let groups = ls $configs | where type == dir | get name | path basename
    assert ($SECRETS_GROUP in $groups or not ($REPO | path join $SUBMODULE | path exists)) $"lint-modules: ($SECRETS_GROUP) is no group"
    let deps = $groups | where {|g| $configs | path join $g dependencies.txt | path exists }
        | each {|g| [$g (names-read ($configs | path join $g dependencies.txt))] } | into record
    let bad_deps = $deps | items {|g, ds|
        $ds | where $it not-in $groups | each { $"configs/($g)/dependencies.txt: '($in)' is not a group" }
    } | flatten

    let bad_marks = glob $"($configs)/**/dependencies.txt" --exclude [$"($SECRETS_GROUP)/**"] | each {|df|
        dependency-lines $df | where {|w| ($w | length) > 2 or (($w | length) == 2 and $w.1 != $DEPENDENCY_UNORDERED) }
        | each {|w| $"(rel $df): '($w | str join ' ')', wants a name, then at most ($DEPENDENCY_UNORDERED)" }
    } | flatten

    let siblings = glob $"($configs)/*/*/**/dependencies.txt" | each {|df|
        let grp = $df | path relative-to $configs | path split | first
        names-read $df | where {|d| not ($configs | path join $grp $d mod.nu | path exists) }
            | each { $"(rel $df): '($in)' is no module of configs/($grp)" }
    } | flatten

    # a group's `use` of another group or meta dep on one of its modules must be declared; a plain path read is not
    let reach_skip = [base $SECRETS_GROUP]

    let undeclared = glob $"($configs)/*/**/*.nu" --exclude [$"($SECRETS_GROUP)/**"] | each {|f|
        let grp = $f | path relative-to $configs | path split | first
        let dir = $f | path dirname
        let text = open --raw $f

        let used = $text | parse --regex '(?m)^\s*(?:export )?use (?<p>\.\.?/\S+)' | get p | each {|p|
            let target = $dir | path join $p | path expand --no-symlink
            if ($target | str starts-with $"($configs)/") { $target | path relative-to $configs | path split | first }
        } | compact

        let metas = if ($f | path basename) == "mod.nu" {
            $text | parse --regex '(?:deps|reads): \[(?<d>[^\]]*)\]' | get d | split row " " | where $it =~ "/" | each { split row "/" | first }
        } else { [] }

        $used ++ $metas | uniq | where {|h|
            $h != $grp and $h not-in $reach_skip and $h in $groups and $h not-in ($deps | get --optional $grp | default [])
        }
        | each {|h| $"(rel $f): reaches configs/($h), which configs/($grp)/dependencies.txt does not name" }
    } | flatten

    assert ($deps | is-not-empty) "lint-modules: no group declares what it reaches"
    $bad_deps ++ $bad_marks ++ $siblings ++ $undeclared
}

# Every module's mod.nu, the root modules' included.
def mod-files []: nothing -> list<path> {
    let modules = glob $"($REPO)/configs/**/mod.nu" --exclude $SECRETS_DATA
    assert ($modules | is-not-empty) $"mod-files: no module under ($REPO)/configs"
    let roots = $ROOT_MODULES | each {|r| $REPO | path join $r mod.nu } | where ($it | path exists)
    assert ($roots | is-not-empty) $"mod-files: none of the root modules exists: ($ROOT_MODULES | str join ' ')"
    $modules ++ $roots
}

def lint-layers []: nothing -> list<string> {
    # both rules read the same list: an unmatched word lets a root verb read a user's home
    assert ("$nu.home-dir" =~ $NU_USER_FACT and "profile-has x" =~ $NU_USER_FACT) $"lint-layers: ($NU_USER_FACT) misses a user fact"
    assert ("system" in $VERBS) $"lint-layers: no system verb among ($VERBS | str join ' '), its rules would match nothing"
    let mods = mod-files
    let verb_body = $"\(?ms\)^export def \(?:--\\S+ \)*\(?<verb>($VERBS | str join '|')\) \\[.*?^\\}"

    let verbs = $mods | each {|f|
        let text = open --raw $f

        $text | parse --regex $"\(?<body>($verb_body)\)" | each {|m|
            let line = ($text | split row $m.body | first | lines | length) + 1
            let body = $m.body | lines | where not ($it | str trim --left | str starts-with "#") | str join "\n"
            let fact = $body | parse --regex $NU_USER_FACT | get --optional 0.capture0

            [
                (if $m.verb == "system" and $fact != null { $"(rel $f):($line): '($fact)' in the system verb, a user fact belongs in link" })
                (if $m.verb != "system" and (unquote $body {|q| false }) =~ $SUDO {
                    $"(rel $f):($line): sudo in the ($m.verb) verb, move it to system"
                })
            ] | compact
        } | flatten
    } | flatten

    assert ($verbs | all { $in =~ ':[1-9][0-9]*: ' }) $"lint-layers: a finding without its line: ($verbs | str join ' | ')"
    let marker = ["is_" "personal"] | str join
    let own = open --raw ($REPO | path join scripts lib gate.nu)
    assert not ($own | str contains $marker) $"lint-layers: ($marker) written out here would be its own finding"

    # git grep over the walk's files (tracked and untracked, not ignored), binaries skipped: the wallpapers are 250 MB
    let personal = ^git -C $REPO grep --untracked -l -I -F $marker -- . $":!($SUBMODULE)" $":!($WALK_EXCLUDE)"
        | complete | get stdout | lines | each { $"($in): ($marker), use profile-has or a machine fact" }

    $verbs ++ $personal
}

# The engine's internals a mod.nu never imports: its records and plans come through module.nu's exports.
const ENGINE_INTERNAL = [
    converge.nu fetch.nu internal.nu ledger.nu migrate.nu modules.nu options.nu pipeline.nu pipeline-cli.nu run.nu
    state.nu system-apply.nu
]

def lint-engine-imports []: nothing -> list<string> {
    let gone = $ENGINE_INTERNAL | where {|f| not ($REPO | path join scripts lib $f | path exists) }
    assert ($gone | is-empty) $"lint-engine-imports: guards files the engine no longer has: ($gone | str join ' ')"
    assert equal ($ENGINE_INTERNAL | uniq) $ENGINE_INTERNAL "lint-engine-imports: a file guarded twice"
    mod-files | each {|f|
        open --raw $f | lines | enumerate | each {|l|
            let used = $l.item | parse --regex '^\s*(?:export )?use (?<file>[a-z0-9-]+\.nu)\b' | get --optional 0.file
            if $used != null and $used in $ENGINE_INTERNAL {
                $"(rel $f):($l.index + 1): use ($used) reaches into the engine; take it from module.nu's exports"
            }
        } | compact
    } | flatten
}

# the consts of a mod.nu the engine reads (modules-scan)
const MODULE_CONSTS = [meta options]

# A mod.nu exports only verbs, hooks, the engine's consts, its own steps and names other modules import.
def lint-exports []: nothing -> list<string> {
    let mods = mod-files

    let imported = glob $"($REPO)/{configs,scripts}/**/*.nu" --exclude ($SECRETS_DATA | each { $"configs/($in)" }) | each {|f|
        open --raw $f | parse --regex 'use \S*mod\.nu \[(?<names>[^\]]*)\]' | get names | split row --regex '\s+' | where $it != ""
    } | flatten | uniq
    assert ($imported | is-not-empty) "lint-exports: no file imports from a mod.nu, every shared name would be a finding"
    let shadowed = $VERBS | where $it in ($HOOKS ++ $MODULE_CONSTS)
    assert ($shadowed | is-empty) $"lint-exports: a verb is also a hook or const: ($shadowed | str join ' ')"

    $mods | each {|f|
        let text = open --raw $f
        let steps = $text | parse --regex 'step "?(?<name>[a-z0-9-]+)' | get name
        let barriers = $text | parse --regex 'barrier: \{run: (?<name>[a-z0-9-]+)' | get name
        let allowed = $VERBS ++ $HOOKS ++ $MODULE_CONSTS ++ $steps ++ $barriers ++ $imported

        $text | lines | enumerate | where ($it.item | str starts-with "export ") | each {|l|
            let names = if ($l.item | str starts-with "export use ") {
                $l.item | parse --regex '\[(?<names>[^\]]*)\]' | get --optional 0.names | default "*" | split row " " | where $it != ""
            } else {
                $l.item | parse --regex '^export (?:def(?: --\S+)*|alias|extern|const) "?(?<name>[A-Za-z0-9_-]+)' | get name
            }

            $names | where $it not-in $allowed | each {|name|
                $"(rel $f):($l.index + 1): export ($name) is no verb \(($VERBS | str join ' ')\), step or import; make it a plain def or const"
            }
        } | flatten
    } | flatten
}

def lint-sync []: nothing -> list<string> {
    let files = glob $"($REPO)/configs/**/*.{sh,nu,py}" --exclude $SECRETS_DATA | append (glob $"($REPO)/scripts/**/*.{sh,nu}")
        | append [($REPO | path join bootstrap.sh)]
    assert ($files | any { str ends-with ".sh" }) "lint-sync: no shell script to check"
    let copy = $"cp a (['$HOME' sync b] | path join)"
    assert ($copy =~ $SYNC_PATH and $copy =~ $SYNC_WRITE) $"lint-sync: its patterns miss ($copy)"

    $files | where ($it | path exists) | each {|f|
        code-lines $f | where ($it.line | str contains "/sync") | each {|l|
            let code = unquote ($l.line | split row " #" | first) {|q| $q =~ $SYNC_PATH }
            let writes = $code | parse --regex $SYNC_PATH | any {|m| not ($m.tail =~ `^["']?(\s|$)` or ($m.tail | str starts-with "/.stignore")) }
            if $writes and $code =~ $SYNC_WRITE { $"(rel $f):($l.n): writes into ~/sync, which only syncthing may fill" }
        } | compact
    } | flatten
}

# Rc functions run in agents' shells too, so their root goes through sudo-at-terminal, which refuses an agent.
const RC_FILES = [
    configs/core/zsh/config/zshrc configs/core/zsh/config/zshenv
    configs/core/nushell/config/config.nu configs/core/nushell/config/env.nu
]
const RC_DROPINS = "configs/**/{aliases.nu,*.zsh}"
const RC_ESCALATE = r#'(^|[\s;&|({="'^])(sudo|pkexec|run0|doas|su)(\s|$)'#
const RC_GUARD = '^(def --wrapped )?sudo-at-terminal\b'

def lint-rc-escalation []: nothing -> list<string> {
    let dropins = glob ($REPO | path join $RC_DROPINS) --exclude $SECRETS_DATA
    assert ($dropins | is-not-empty) $"lint-rc-escalation: nothing matches ($RC_DROPINS)"
    let gone = $RC_FILES | where {|f| not ($REPO | path join $f | path exists) }
    assert ($gone | is-empty) $"lint-rc-escalation: rc files moved, unchecked now: ($gone | str join ' ')"
    assert ([sudo pkexec run0 doas su] | all {|tool| $"  ($tool) id" =~ $RC_ESCALATE }) "lint-rc-escalation: its pattern misses a way to root"

    $RC_FILES | each {|f| $REPO | path join $f } | append $dropins | uniq | where ($it | path exists) | each {|f|
        let raw = open --raw $f | lines

        let guards = $raw | enumerate | where ($it.item =~ $RC_GUARD) | each {|g|
            let end = $raw | enumerate | skip ($g.index + 1) | where ($it.item | str starts-with "}") | get --optional 0.index
            {first: ($g.index + 1), last: ($end | default ($raw | length) | $in + 1)}
        }

        code-lines $f | where {|l| $l.line =~ $RC_ESCALATE and not ($guards | any {|g| $l.n >= $g.first and $l.n <= $g.last }) }
        | each {|l| $"(rel $f):($l.n): escalates outside sudo-at-terminal, an agent's shell would reach root through it" }
    } | flatten
}

const ROOT_FILES = [
    .editorconfig .gitattributes .gitignore .gitleaks.toml .gitmodules .ruff.toml .shellcheckrc AGENTS.md FEATURES.md
    LICENSE.md README.md TODO.md bootstrap.sh
]
const ROOT_DIRS = [configs migrations mirror platforms profiles scripts showcase themes wallpapers]
const GROUP_FILES = [AGENTS.md dependencies.txt]

# dot sync commits with `git add .`: a file some tool dropped in the checkout must stop it, not ride along.
export def lint-stray [repo: path = $REPO]: nothing -> list<string> {
    let both = $ROOT_FILES | where $it in $ROOT_DIRS
    assert ($both | is-empty) $"lint-stray: a file and a dir at once: ($both | str join ' ')"
    let nested = $ROOT_FILES ++ $ROOT_DIRS | where { str contains "/" }
    assert ($nested | is-empty) $"lint-stray: a name at the root holds no slash: ($nested | str join ' ')"
    let files = tracked-files $repo --untracked | where {|f| $repo | path join $f | path exists }

    $files | each {|f|
        let parts = $f | split row "/"

        let stray = match ($parts | length) {
            1 => ($f not-in $ROOT_FILES and $f not-in $ROOT_DIRS)
            _ => {
                let loose = ($parts | length) == 2 or (($parts | length) == 3 and $parts.2 not-in $GROUP_FILES)
                $parts.0 not-in $ROOT_DIRS or ($parts.0 == configs and $f != $SUBMODULE and $loose)
            }
        }

        if $stray { $"($f): not a file of the repo's layout, a tool's leftover? remove it or add it where it belongs" }
    } | compact
}

# Every platform file as platform-load validates it: keys, groups, typed facts (a new fact goes in PLATFORM_FACTS).
def lint-platforms []: nothing -> list<string> {
    let files = platform-files $REPO
    assert ($files | is-not-empty) $"lint-platforms: no platform in ($REPO)"
    let options = $files | where { str ends-with ".options.nuon" }
    assert ($options | is-empty) $"lint-platforms: options read as a platform: ($options | str join ' ')"
    $files | each {|f| platform-errors $REPO (open $f) (rel $f) } | flatten
}

export const NU_PITFALLS = [
    [pattern why];
    ['\bexec \^' "exec takes the bare name, the caret becomes part of it"]
    ["\\$'[^']*\\\\\\(" "\\( is no escape inside $'...'"]
    ['\bnot \((\^|do )[^()]*\)\.[a-z_]+ *(==|!=|<|>)' "not binds before the comparison, compare with != instead"]
    ['^\s*else\b' "else must follow the closing brace on the same line"]
    ['\$"\((into|encode|decode) ' "an interpolation does not pipe $in into its command, pass it explicitly"]
    ["\\$'[^']*\\(\\\\" "a ( inside $'...' starts a subexpression, build the regex with + instead"]
]

# A command or alias some nushell file of the repo defines, whatever module it sits in.
const NU_DEFINED = '(?m)^\s*(?:export )?(?:def|alias|extern)(?: --\S+)* "?(?<name>[^\s"\[]+)'

# Words nu's parser takes for an external call inside an interpolated string, a caret call excepted; nu runs
# them, so a literal `(Sunday)` crashes only once the string is built; known holds the names the repo defines.
export def interpolation-words-find [text: string, known: list<string>]: nothing -> table<n: int, name: string> {
    mut depth = 0
    mut previous = ""
    mut words = []

    for token in (ast --flatten $text) {
        if $token.shape == shape_string_interpolation {
            $depth = if ($token.content | str starts-with "$") { $depth + 1 } else { $depth - 1 }
        } else if $token.shape == shape_external and $depth > 0 and not ($previous | str ends-with "^") and $token.content not-in $known {
            $words = $words | append {start: $token.span.start, name: $token.content}
        }

        $previous = $token.content
    }

    assert ($depth == 0) $"interpolation-words-find: ends ($depth) strings deep, words outside one would count"
    if ($words | is-empty) { return [] }
    assert ($words | all { $in.name not-in $known }) "interpolation-words-find: reports a name the repo defines"
    let bytes = $text | into binary

    $words | each {|w| {n: ($bytes | first $w.start | decode utf-8 | split row "\n" | length), name: $w.name} }
}

# Engine files whose process starts no job threads, where nu's mkdir and cp stay.
const UMASK_RACE_EXEMPT = [bench.nu bootstrap.nu checks.nu iso.nu iso-install.nu stage-report.nu vm.nu]
# Scripts outside it whose mkdir and cp can run beside a par-each or job thread of their own process.
const UMASK_RACE_THREADED = [
    configs/desktop/cursor/mod.nu configs/desktop/quickshell/test/toggles-world.nu
    configs/desktop/quickshell/config/scripts/lib/shell.nu configs/desktop/quickshell/config/scripts/disk-speedtest.nu
    configs/desktop/quickshell/config/plugins/bar/widgets/weather.nu
    configs/desktop/quickshell/config/plugins/bar/widgets/obs-status.nu
]

# The lines of nu's own mkdir and cp calls, which set the umask to 0 and back (see dir-create in state.nu).
export def umask-racers-find [text: string]: nothing -> list<int> {
    let bytes = $text | into binary
    let tokens = ast --flatten $text
    assert (($tokens | is-not-empty) or ($text | str trim | is-empty)) "umask-racers-find: nu gave no token of the text, it would pass unread"
    let found = $tokens | where shape == shape_internalcall and content in [mkdir cp]
        | each {|token| $bytes | first $token.span.start | decode utf-8 | split row "\n" | length }
    assert ($found | all { $in <= ($text | lines | length) }) $"umask-racers-find: a line past the text's end: ($found | to nuon)"
    $found
}

def lint-umask-race []: nothing -> list<string> {
    let gone = $UMASK_RACE_EXEMPT | where {|f| not ($REPO | path join scripts lib $f | path exists) }
    assert ($gone | is-empty) $"lint-umask-race: exempts files that are gone: ($gone | str join ' ')"
    let moved = $UMASK_RACE_THREADED | where {|f| not ($REPO | path join $f | path exists) }
    assert ($moved | is-empty) $"lint-umask-race: threaded files moved: ($moved | str join ' ')"
    glob $"($REPO)/scripts/lib/*.nu" | where {|f| not ($f | str ends-with ".test.nu") and ($f | path basename) not-in $UMASK_RACE_EXEMPT }
    | append ($UMASK_RACE_THREADED | each {|f| $REPO | path join $f })
    | par-each {|f|
        umask-racers-find (open --raw $f) | each {|n|
            $"(rel $f):($n): nu's mkdir and cp race the umask to 0 under job threads; use dir-create or ^cp"
        }
    } | flatten
}

def lint-interpolation [scripts: list<path>]: nothing -> list<string> {
    assert ($scripts | is-not-empty) "lint-interpolation: no script to check"
    let files = $scripts | each {|f| {file: $f, text: (open --raw $f)} }
    let defined = $files | each { $in.text | parse --regex $NU_DEFINED | get name } | flatten | uniq
    assert ("lint-interpolation" in $defined) "lint-interpolation: misses the repo's own defs, each call of one would be a finding"
    assert ("" not-in $defined) "lint-interpolation: a definition without a name"

    $files | par-each {|f|
        interpolation-words-find $f.text $defined | each {|w|
            ($"(rel $f.file):($w.n): \(($w.name)\) in an interpolated string runs as a command; "
                + 'call an external with ^, write a literal paren as \( \)')
        }
    } | flatten
}

const SHEBANG_BYTES_MAX = 256

# A file's first #! line, else empty; only that line is decoded, so a multi-byte char cut later cannot hide it.
export def shebang [head: binary]: nothing -> string {
    assert (($head | bytes length) <= $SHEBANG_BYTES_MAX) $"shebang: handed ($head | bytes length) bytes, a whole file"
    if ($head | bytes at 0..1) != 0x[2321] { return "" }
    let end = $head | bytes index-of 0x[0a]
    try { $head | bytes at 0..<(if $end < 0 { $head | bytes length } else { $end }) | decode utf-8 } catch { "" }
}

def file-shebang [path: path]: nothing -> string {
    assert (($path | path type) == file) $"file-shebang: ($path) is no file"
    let line = shebang (open --raw $path | into binary | first $SHEBANG_BYTES_MAX)
    assert ($line == "" or ($line | str starts-with "#!")) $"file-shebang: ($path) starts with ($line | to nuon)"
    $line
}

# The code lines of text matching a pattern row; the whole text is matched first, so a clean file costs one match.
export def patterns-find [text: string, patterns: table<pattern: string, why: string>]: nothing -> table<n: int, why: string> {
    assert ($patterns | is-not-empty) "patterns-find: no pattern, everything passes"
    assert ($patterns | all { $in.why != "" }) "patterns-find: a finding would not say why"
    let hits = $patterns | where {|p| $text =~ $"\(?m\)($p.pattern)" }
    if ($hits | is-empty) { return [] }

    $text | lines | enumerate | where not ($it.item | str trim --left | str starts-with "#") | each {|l|
        $hits | where {|p| $l.item =~ $p.pattern } | each {|p| {n: ($l.index + 1), why: $p.why} }
    } | flatten
}

def lint-patterns [files: list<path>, patterns: table]: nothing -> list<string> {
    assert ($files | is-not-empty) "lint-patterns: no file to check"
    assert ($patterns.why | all { $in != "" }) "lint-patterns: a finding that names no way out"
    $files | each {|f| patterns-find (open --raw $f) $patterns | each {|h| $"(rel $f):($h.n): ($h.why)" } } | flatten
}

# A shebang script runs directly, so it needs its executable bit in git; untracked ones count too.
def lint-exec-bits []: nothing -> list<string> {
    let scripts = tracked-files $REPO --untracked | uniq | each {|f| $REPO | path join $f }
        | where {|p| ($p | path type) == file and (open --raw $p | into binary | bytes at 0..1) == 0x[2321] }

    assert ($scripts | is-not-empty) "lint-exec-bits: no shebang script, find would list the working directory"
    assert (($REPO | path join scripts dot.nu) in $scripts) "lint-exec-bits: misses scripts/dot.nu, which every machine runs"
    ^find ...$scripts -not -executable | lines | each { $"(rel $in): has a shebang but is not executable, chmod +x it" }
}

# sim.test.nu's own knobs: the engine never branches on one; the class keeps this line from matching itself
const SIM_KNOB = 'DOT_SI[M]_'
const SIM_KNOB_ALLOWED = [':!*.test.nu' ':!*.test.sh' ':!*.md']

# A simulation knob only in tests and docs, so the code a simulation drives is the code that ships.
export def lint-sim-knobs [repo: path = $REPO]: nothing -> list<string> {
    assert ($repo | path join .git | path exists) $"lint-sim-knobs: ($repo) is no checkout, git grep would find nothing"
    let found = ^git -C $repo grep --untracked -I -n -P $SIM_KNOB -- . ...$SIM_KNOB_ALLOWED $":!($SUBMODULE)" | complete
    # 1 is no match; more is a search that never ran
    if $found.exit_code > 1 { error make {msg: $"lint-sim-knobs: git grep: ($found.stderr | str trim)"} }

    $found.stdout | lines
    | each { $"($in | split row ':' | first 2 | str join ':'): a simulation knob outside a test, the engine must not branch on it" }
}

# A wrapped main's first line: main or a "main <sub>" subcommand, its flags in any order.
const WRAPPED_MAIN = '^\s*(?:export )?def (?:--[\w-]+ )*--wrapped (?:--[\w-]+ )*(?:main\b|"main[ "])'

# The lines of wrapped mains whose signature types a positional or the rest as anything but any: nu parses a script's
# argv, so such a parameter refuses a bare true, false or null before main runs (`dot set x false`).
export def wrapped-typed-find [text: string]: nothing -> list<int> {
    assert ('def --wrapped "main x" [...a: any] {' =~ $WRAPPED_MAIN) "wrapped-typed-find: its pattern misses a wrapped subcommand"
    let lines = $text | lines

    let found = $lines | enumerate | where {|l| $l.item =~ $WRAPPED_MAIN } | each {|l|
        let after = $lines | skip $l.index | each { str replace --regex '\s#.*$' '' } | str join "\n"
        let signature = $after | parse --regex '(?s)\[(?<s>[^\]]*)\]' | get --optional 0.s | default ""
        # a flag's name follows -- and is skipped; a positional's or the rest's follows a blank, a comma or the bracket
        let typed = $signature | parse --regex '(?:^|[\s,\[])(?:\.\.\.)?[a-z_][\w-]*\??\s*:\s*(?<type>[a-z]\w*)' | where type != any

        if ($typed | is-not-empty) { $l.index + 1 }
    } | compact

    assert equal ($found | uniq) $found $"wrapped-typed-find: one main found twice: ($found | to nuon)"
    $found
}

# Every wrapped main of the repo's nu scripts takes its argv untyped; a test's fixtures are text, not a main.
def lint-wrapped-rest [scripts: list<path>]: nothing -> list<string> {
    assert ($scripts | is-not-empty) "lint-wrapped-rest: no script to check"
    let shipped = $scripts | where not ($it | str ends-with ".test.nu")
    assert ($shipped | any {|f| (open --raw $f) =~ $"\(?m\)($WRAPPED_MAIN)" }) "lint-wrapped-rest: no script wraps its main, the rule checks nothing"
    $shipped | each {|f|
        wrapped-typed-find (open --raw $f) | each {|n|
            $"(rel $f):($n): a wrapped main's typed parameter refuses true, false and null in argv; leave it untyped"
        }
    } | flatten
}

# `path self | path expand | path dirname --num-levels <n>` must climb exactly to the repo root (or an existing join).
def lint-self-depth [scripts: list<path>]: nothing -> list<string> {
    assert ($scripts | is-not-empty) "lint-self-depth: no script to check"
    assert ($scripts | all { str starts-with $"($REPO)/" }) "lint-self-depth: a script of another checkout climbs to another root"
    $scripts | where ($it | path basename) != "gate.test.nu" | each {|f|
        code-lines $f | each {|l|
            let hit = $l.line | parse --regex 'path self \| path expand \| path dirname --num-levels (?<n>\d+)(?<rest>.*)' | get --optional 0
            if $hit == null { return null }
            let dir = $f | path dirname --num-levels ($hit.n | into int)
            let join = $hit.rest | parse --regex '^\s*\|\s*path join (?<p>[\w./ -]+?)\s*(?:\||$)' | get --optional 0.p
            let ok = if $join == null { $dir == $REPO } else { $dir | path join ...($join | split row " ") | path exists }

            if $ok { null } else { $"(rel $f):($l.n): --num-levels ($hit.n) climbs to (rel $dir), not the repo root" }
        } | compact
    } | flatten
}

# A linked script's relative `use` and `path self` resolve against its ~/.local/bin link until `path expand`.
export const LINKED_RELATIVE = [
    [pattern why];
    [`^\s*(?:export )?(?:use|source|source-env|overlay use) ['"]?(?:\.|[^\s$('"]*\.nu\b)`
        "a relative use resolves against the ~/.local/bin link; join it to `path self | path expand | path dirname`"]
    ['\bpath self +[^\s|)]' "`path self <rel>` resolves against the ~/.local/bin link; use `path self | path expand | path dirname --num-levels <n>`"]
    ['\bpath self *\| *path dirname\b' "`path self | path dirname` is the ~/.local/bin link's dir; put `path expand` before it"]
]

# Every file a mod.nu passes to link-commands, the const lists and the lets' globs it spreads included; never mod.nu or a test.
export def linked-scripts []: nothing -> list<path> {
    let linked = mod-files | each {|f|
        let dir = $f | path dirname
        let text = open --raw $f

        code-lines $f | where ($it.line =~ '\blink-commands\b') | each {|l|
            let args = $l.line | split row "link-commands" | last
            let spread = $args | parse --regex '\$(?<v>[A-Za-z_][A-Za-z0-9_]*)' | get v
            let consts = $spread | each {|v|
                $text | parse --regex $"\(?ms\)^\(?:export \)?const ($v) = \\[\(?<files>[^\\]]*\)\\]" | get files
            } | flatten
            let literals = [$args] ++ $consts | each { parse --regex '(?:^|[\s(])(?<f>[\w./-]+\.(?:nu|sh))\b' | get f } | flatten
                | each {|n| $dir | path join $n }
            # a let joining other lets, one step deep
            let joined = $spread | each {|v|
                $text | parse --regex $"\(?m\)^\\s*let ($v) = \(?<joined>.*)$" | get joined | parse --regex '\$(?<v>[a-z_][a-z0-9_]*)' | get v
            } | flatten
            let vars = $spread ++ $joined | uniq
            let lets = $vars | each {|v| $text | parse --regex $"\(?m\)^\\s*let ($v) = glob '?\(?<g>[^'\\s\)]+\)" | get g } | flatten
            let globs = $args | parse --regex "glob '?(?<g>[^'\\s)]+)" | get g | append $lets | each {|g| glob ($dir | path join $g) } | flatten

            $literals ++ $globs
        } | flatten
    } | flatten | where {|p| ($p | path exists) and ($p | path basename) != "mod.nu" and not ($p =~ '\.test\.(nu|sh)$') } | uniq | sort
    assert ($linked | is-not-empty) "linked-scripts: no mod.nu links a command"
    assert (($REPO | path join scripts dot.nu) in $linked) "linked-scripts: misses scripts/dot.nu, which every machine links"
    $linked
}

# ASCII only, except where the bytes are content: keyboard legend, prompt glyphs, KDE rc text, accents, names.
const ASCII_ALLOW = [
    '^configs/base/keyboard/config/sofle_choc/keymap\.c$' '\.age$' '^configs/core/herdr/scripts/herdr-open\.nu$'
    '^configs/core/starship/config/starship\.toml$' '^configs/desktop/plasma/.*rc$'
    '^configs/programming/nvim/config/snippets/tex\.lua$' '^configs/programming/trmnl-claude/config/template-.*\.html$'
    '^wallpapers/CREDITS\.md$'
]

def lint-ascii []: nothing -> list<string> {
    let tracked = tracked-files $REPO
    let dead = $ASCII_ALLOW | where {|re| not ($tracked | any {|f| $f =~ $re }) }
    assert ($dead | is-empty) $"lint-ascii: allows files that are gone: ($dead | str join ' ')"
    let found = ^git -C $REPO grep --untracked -I -l -P '[^\x00-\x7F]' -- . $":!($SUBMODULE)" | complete
    if $found.exit_code > 1 { error make {msg: $"lint-ascii: git grep: ($found.stderr | str trim)"} }

    $found.stdout | lines
    | where {|f| not ($ASCII_ALLOW | any {|re| $f =~ $re }) }
    | each { $"($in): non-ASCII bytes; use ASCII or an escape like \\u{2502}" }
}

def order-check [ctx: record, verb: string, flags: string]: nothing -> list<string> {
    assert ($verb in $VERBS) $"order-check: no verb ($verb)"
    assert ($ctx.modules | is-not-empty) $"order-check ($verb): no module to order"
    try { modules-graph $ctx.repo ($ctx.modules | where {|m| $verb in $m.verbs and $m.cfg.enable }) | ignore; [] } catch {|e|
        [$"run order \(dot plan --order($flags)\): ($e.msg)"]
    }
}

# Why an options file's values do not resolve over its platform's modules; their own spec errors are left to load.
export def platform-options-errors [modules: table, file: string, options: record]: nothing -> list<string> {
    assert ($file != "") "platform-options-errors: the errors of a nameless file would match every line"
    assert ($modules | is-not-empty) $"platform-options-errors: no module to resolve ($file) over"
    let resolved = options-resolve $modules {options_file: $file, options: $options} null
    # an enable the platform's own groups overrule is only noted on a machine, in the repo it is a mistake
    $resolved.errors ++ $resolved.notes | where ($it | str starts-with $"($file): ")
}

# A changed or dropped option breaks only the machines and logins whose options file still sets it, at their next run.
def platform-options-check [repo: path]: nothing -> list<string> {
    let machine_files = options-files ($repo | path join platforms)
    assert ($machine_files | is-not-empty) $"platform-options-check: no options file in ($repo)/platforms"
    let platforms = $machine_files | each {|f|
        let platform = options-owner $f
        let groups = if ($platform | path exists) { open $platform | get --optional groups | default [] } else { [] }
        platform-options-errors (modules-discover $repo $groups) (rel $f) (open $f)
    } | flatten

    # a profile's login may sit on any machine: its options resolve over every module, as the profile layer
    let login_files = options-files ($repo | path join profiles)
    assert ($login_files | is-not-empty) $"platform-options-check: no options file in ($repo)/profiles"
    let profiles = $login_files | each {|f|
        let file = rel $f
        options-resolve (modules-discover $repo []) {options_file: null, options: {}} {options_file: $file, options: (open $f)}
        | get errors | where ($it | str starts-with $"($file): ")
    } | flatten

    $platforms ++ $profiles
}

# A nushell line without its comment: a whole-line one leaves nothing, a trailing one is cut outside quotes.
def fail-closed-code [line: string]: nothing -> string {
    assert ('"a # b"' =~ $NU_QUOTED) "fail-closed-code: a # inside quotes would cut the line"
    assert ("\n" not-in $line) "fail-closed-code: the comment of the first line would take the next ones along"
    if ($line | str trim --left | str starts-with "#") { return "" }
    $line | str replace --regex (r#'^((?:'# + $NU_QUOTED + r#'|[^"'`#])*)\s#.*$'#) '$1'
}

# The line and the headers of every block around it, found by indentation; an else brings its if along.
def fail-closed-scope [lines: list<string>, index: int]: nothing -> list<string> {
    assert ($index in 0..<($lines | length)) $"fail-closed-scope: no line ($index) of ($lines | length)"
    let indent = {|l| ($l | str length) - ($l | str trim --left | str length) }
    mut limit = do $indent ($lines | get $index)
    mut scope = [($lines | get $index)]

    for i in (seq ($index - 1) -1 0) {
        if $limit == 0 { break }
        let line = $lines | get $i
        let at = do $indent $line

        if ($line | str trim) == "" or $at >= $limit { continue }
        $scope = $scope | append $line
        $limit = if ($line | str trim --left | str starts-with "}") { $at + 1 } else { $at }
    }

    assert ($limit >= 0) $"fail-closed-scope: left of column 0 at line ($index)"
    $scope
}

# Lines switching the unit off under a condition on the gate binary, with the lets and consts it reads resolved.
def fail-closed-gated [file: record, unit: string, gate: string]: nothing -> list<string> {
    assert ($unit =~ $UNIT_EXT) $"fail-closed-gated: ($unit) is no unit"
    assert ($gate =~ '^[a-z0-9-]+$') $"fail-closed-gated: ($gate) is no bare command name"
    let lines = $file.text | lines | each { fail-closed-code $in }
    let code = $lines | str join "\n"
    let scalars = $code | parse --regex $FAIL_CLOSED_CONST | each {|c| {name: $c.name, values: [$c.value]} }

    let lists = $code | parse --regex $FAIL_CLOSED_LIST
        | each {|c| {name: $c.name, values: ($c.values | split row --regex '\s+' | where $it != "" | str trim --char '"')} }

    let consts = $scalars ++ $lists
    let lets = $code | parse --regex $FAIL_CLOSED_LET | each {|l| [$l.name $l.value] } | into record
    let names = $consts | where $unit in $it.values | each { $"\\$($in.name)\\b" }
    let unit_re = [($unit | str replace --all "." '\.')] ++ $names | str join "|"
    let gate_re = $"\(which\\s+['\"]?|/usr/bin/|/bin/|id -u\\s+\)($gate)\\b"

    $lines | enumerate | where {|l| $l.item =~ $FAIL_CLOSED_OFF } | each {|l|
        let scope = fail-closed-scope $lines $l.index | str join "\n"
        let read = $scope | parse --regex '\$(?<v>[a-z_][a-z0-9_-]*)' | get v | uniq | each {|v| $lets | get --optional $v } | compact

        let resolved = $consts | reduce --fold ([$scope] ++ $read | str join "\n") {|c, acc|
            $acc | str replace --all --regex $"\\$($c.name)\\b" ($c.values | str join " ")
        }

        if $scope =~ $unit_re and $resolved =~ $gate_re {
            ($"($file.file):($l.index + 1): switches ($unit) off when ($gate) is missing, which fails open; "
                + $"keep it on, its escape route fetches ($gate)")
        }
    } | compact
}

# Each fail-closed unit keeps its escape route, and no nushell file switches it off for lacking its gate binary.
export def fail-closed-find [repo: path, files: table<file: string, text: string>]: nothing -> list<string> {
    assert ($FAIL_CLOSED | all { $in.escape !~ '^\s*$' }) "fail-closed-find: an empty escape route is found in any file"
    assert equal ($files.file? | default [] | uniq | length) ($files | length) "fail-closed-find: a file twice reports its lines twice"
    let lost = $FAIL_CLOSED | each {|e|
        let path = $repo | path join $e.file
        let text = if ($path | path exists) { open --raw $path } else { "" }
        if not ($text =~ $e.escape) { $"($e.file): lost ($e.unit)'s escape route, wants a match for ($e.escape)" }
    } | compact

    let gates = $FAIL_CLOSED | select unit gate | uniq

    let off = $files | each {|f|
        $gates | where {|g| $f.text | str contains $g.unit } | each {|g| fail-closed-gated $f $g.unit $g.gate } | flatten
    } | flatten

    $lost ++ $off
}

def lint-fail-closed []: nothing -> list<string> {
    let files = glob $"($REPO)/configs/*/**/*.nu" --exclude [$"($SECRETS_GROUP)/**" "**/*.test.nu"]
    assert ($files | is-not-empty) "lint-fail-closed: no nushell file to check"
    let texts = $files | each {|f| {file: (rel $f), text: (open --raw $f)} }
    let unnamed = $FAIL_CLOSED.unit | uniq | where {|unit| not ($texts.text | any { str contains $unit }) }
    assert ($unnamed | is-empty) $"lint-fail-closed: no module names ($unnamed | str join ' '), so nothing guards it"
    fail-closed-find $REPO $texts
}

# The system layer loads first and in its own scope, so the user layer's app dirs stay out of it.
export def gate-loaded [repo: path]: nothing -> list<string> {
    assert ($repo | path join configs | path exists) $"gate-loaded: ($repo) holds no modules"
    let system = do { order-check (pipeline-load $repo system) system " --system" }
    assert (($env.DOT_LAYER? | default user) == user) "gate-loaded: the system layer's scope leaked into the user's"
    let user = pipeline-load $repo user
    (order-check $user link "") ++ $system ++ (platform-options-check $repo)
}

def lint-loaded []: nothing -> list<string> {
    let script = "use gate.nu [gate-loaded]; gate-loaded $env.DOT_REPO | to nuon"
    assert ($REPO | path join scripts lib gate.nu | path exists) $"lint-loaded: ($REPO) has no gate.nu to load the modules with"
    let run = with-env {DOT_REPO: $REPO} { ^nu --no-config-file -I ($REPO | path join scripts lib) -c $script | complete }
    if $run.exit_code != 0 { return [$"modules lint: ($run.stderr | str trim)"] }
    let found = $run.stdout | from nuon
    assert (($found | describe) =~ '^list') $"lint-loaded: gate-loaded printed ($found | describe), no list of findings"
    $found
}

def lint-generated []: nothing -> list<string> {
    let internal = $REPO | path join scripts lib internal.nu
    assert ($internal | path exists) $"lint-generated: no ($internal) to regenerate with"
    let run = ^nu --no-config-file $internal gen --check | complete
    if $run.exit_code == 0 { [] } else { [$"dot internal gen --check: ($run.stdout + $run.stderr | str trim)"] }
}

# What a passing test still has to say: its stderr lines marked `: warn: `, shown as notes that never fail the gate.
export def test-warnings [stderr: string]: nothing -> list<string> {
    $stderr | lines | where $it =~ ': warn: ' | str trim
}

# Each test gets its own temp dir and the run's own cache dir, so tests run side by side and never touch the user's.
def unit-tests []: nothing -> record<findings: list<string>, notes: list<string>> {
    # not the caller's TMPDIR: an agent's lies where apparmor denies 7z and magick, too deep for a unix socket's path
    let cache = mktemp --directory --tmpdir-path $TEST_TMP dot-test-cache-XXXXXX
    # the tests' own temp files: a child a test kills on purpose (a timeout case) never removes its mktemp
    let tmp = mktemp --directory --tmpdir-path $TEST_TMP dot-test-tmp-XXXXXX

    let tests = glob $"($REPO)/{configs,themes,scripts}/**/*.test.{sh,nu}" --exclude ($SECRETS_DATA | each { $"configs/($in)" }) | sort
    assert ($tests | is-not-empty) $"unit-tests: no test in ($REPO)"
    assert ($tests | all { ($in | path type) == file }) "unit-tests: a dir named like a test never runs"
    let runs = $tests | par-each --keep-order --threads (jobs) {|t|
        # null in: an external in each would otherwise read the test's own path as stdin
        let run = with-env {DOT_RUN_FILE: "", FAILURES_FILE: "", DOT_NO_JOURNAL: 1, XDG_CACHE_HOME: $cache, TMPDIR: $tmp} {
            if ($t | str ends-with ".nu") {
                null | ^nu --no-config-file -I ($REPO | path join scripts lib) $t | complete
            } else {
                null | ^bash $t | complete
            }
        }

        if $run.exit_code != 0 {
            {finding: $"(rel $t): failed\n($run.stdout + $run.stderr | str trim --right)"}
        } else {
            {notes: (test-warnings $run.stderr)}
        }
    }

    rm --recursive --force $cache $tmp
    assert (($runs | length) == ($tests | length)) $"unit-tests: ($runs | length) answers for ($tests | length) tests"
    {findings: ($runs | get --optional finding | compact), notes: ($runs | get --optional notes | compact | flatten)}
}

# Every lint finding, one line each, empty when the repo passes; notes are the warnings of passing tests.
export def gate-lint []: nothing -> record<findings: list<string>, notes: list<string>> {
    # a .nu file, or one without extension whose shebang runs nu (the iso stub, git hooks)
    let scripts = walk | where {|path|
        let extension = $path | path parse | get extension
        $extension == "nu" or ($extension == "" and (file-shebang $path) =~ '^#!.*\bnu\b')
    }

    let lints = [
        {|| lint-modules } {|| lint-layout } {|| lint-layers } {|| lint-exports } {|| lint-sync } {|| lint-stray } {|| lint-platforms }
        {|| lint-patterns $scripts $NU_PITFALLS } {|| lint-exec-bits } {|| lint-self-depth $scripts } {|| lint-ascii } {|| lint-loaded }
        {|| lint-generated } {|| lint-fail-closed } {|| lint-rc-escalation } {|| lint-engine-imports } {|| lint-sim-knobs }
        {|| lint-wrapped-rest $scripts } {|| lint-interpolation $scripts } {|| lint-umask-race }
        {|| style-lint }
        {|| lint-patterns (linked-scripts | where ($it | str ends-with ".nu")) $LINKED_RELATIVE }
    ]

    assert ($scripts | is-not-empty) "gate-lint: no nushell script in the walk"
    assert ($scripts | any { str ends-with "/scripts/lib/gate.nu" }) "gate-lint: the walk misses the gate itself"
    let tests = unit-tests
    let findings = ($lints | par-each --keep-order {|lint| do $lint } | flatten) ++ $tests.findings
    assert ($findings | all { $in != "" }) "gate-lint: a finding without a word fails the gate and names nothing"
    {findings: $findings, notes: $tests.notes}
}

def pkgbuild [path: path]: nothing -> bool {
    assert ($path | str starts-with "/") $"pkgbuild: ($path) is told by its place in the checkout"
    ($path | path basename) == "PKGBUILD" or (($path | str starts-with ($REPO | path join mirror pkgbuilds)) and ($path | str ends-with ".install"))
}

# A PKGBUILD and its .install script are bash too, with neither extension nor shebang.
def shell-script [path: path]: nothing -> bool {
    let ext = $path | path parse | get extension
    $ext == "sh" or (pkgbuild $path) or ($ext == "" and (file-shebang $path) =~ '^#!.*\b(ba)?sh\b')
}

def nonzero [label: string, run: record, --stdout]: nothing -> list<string> {
    assert ($label != "") "nonzero: a finding without its tool"
    assert ("\n" not-in $label) $"nonzero: a label of several lines hides its finding: ($label)"
    if $run.exit_code == 0 { return [] }
    let out = (if $stdout { $run.stdout } else { $run.stderr }) | str trim | default --empty ($run.stderr | str trim)
    [(if ($out | is-empty) { $label } else { $"($label):\n($out)" })]
}

def nu-check [files: list<string>]: nothing -> list<string> {
    let absent = $files | where {|f| not ($REPO | path join $f | path exists) }
    assert ($absent | is-empty) $"nu-check: relative to ($REPO) there is no ($absent | str join ' ')"
    assert ($files | all { str ends-with ".nu" }) $"nu-check: more than nushell among ($files | length) files"
    $files | par-each {|f|
        let run = do { cd $REPO; ^nu --no-config-file -I ($REPO | path join scripts lib) --ide-check 50 $f } | complete
        let bytes = open --raw ($REPO | path join $f) | into binary

        $run.stdout + $run.stderr | lines | each {|l| try { $l | from json } catch { null } } | compact
        | where {|d| $d.severity? == "Error" }
        | each {|d|
            assert ($d.span.start <= ($bytes | bytes length)) $"nu-check: ($f) changed while it was checked"
            let prefix = $bytes | first $d.span.start | decode utf-8
            $"($f):($prefix | split row "\n" | length): ($d.message | lines | first)"
        }
    } | flatten | sort
}

# qmllint 6.12 fails a module that only re-exports submodules: the overlay gives it its first submodule's types.
def qml-reexport-overlay [root: path]: nothing -> nothing {
    assert (not ($root | path exists)) $"qml-reexport-overlay: ($root) holds an earlier overlay"
    assert (not ($root | str starts-with $QML_DIR)) $"qml-reexport-overlay: ($root) lies in Qt's own modules"
    glob ($QML_DIR | path join Quickshell * qmldir) | each {|qmldir|
        let dir = $qmldir | path dirname
        let lines = open --raw $qmldir | lines
        let own = $lines | where $it starts-with "typeinfo " | each {|l| $dir | path join ($l | split row " " | last) }

        if ($own | any {|t| (open --raw $t) =~ 'Component \{' }) { return }
        let sub = $lines | where $it starts-with "import " | each { split row " " | get 1 } | get --optional 0
        if $sub == null { return }
        let sub_dir = $QML_DIR | path join ...($sub | split row ".")
        let types = glob ($sub_dir | path join *.qmltypes) | get --optional 0

        if $types == null { return }
        let into = $root | path join ($dir | path relative-to $QML_DIR)
        dir-create $into
        ls $dir | where type == dir | each {|d| ^ln -s $d.name ($into | path join ($d.name | path basename)) }
        ($lines | where not ($it starts-with "typeinfo ")) ++ ["typeinfo reexport.qmltypes"] | str join "\n" | save ($into | path join qmldir)
        ^cp $types ($into | path join reexport.qmltypes)
    } | ignore
}

def qml-lint [files: list<string>]: nothing -> list<string> {
    assert ($files | all { str ends-with ".qml" }) $"qml-lint: more than qml among ($files | length) files"
    assert ($REPO | path join configs desktop quickshell config | path exists) "qml-lint: the shell moved, its qs imports would not resolve"
    tmp-dir-run {|root|
        ^ln -s ($REPO | path join configs desktop quickshell config) ($root | path join qs)
        let overlay = $root | path join overlay
        qml-reexport-overlay $overlay

        $files | each {|f| $REPO | path join $f } | chunks $QMLLINT_CHUNK | par-each --keep-order {|chunk|
            let run = ^$QMLLINT -I $overlay -I $root --json - ...$chunk | complete
            let report = try { $run.stdout | from json } catch { return [$"qmllint: ($run.stderr | str trim | default --empty 'no json report')"] }

            $report.files | each {|f|
                $f.warnings | where type != info | each {|w|
                    let at = $"(rel $f.filename):($w.line? | default 0):($w.column? | default 0)"
                    $"($at): ($w.message | lines | first) [($w.id? | default $w.type)]"
                }
            } | flatten
        } | flatten
    }
}

def --wrapped tool [...cmd: string]: nothing -> record {
    assert ($cmd | is-not-empty) "tool: no command"
    # with only flags left prettier and stylua wait on stdin, ruff takes the whole checkout
    assert (($cmd | last) !~ '^-') $"tool: no file for ($cmd | str join ' ')"
    do { cd $REPO; ^($cmd | first) ...($cmd | skip 1) } | complete
}

# A rendered template: a formatter would split its @key@ placeholders (prettier: @bg@ to @bg @), so formatters skip it.
def template [file: string]: nothing -> bool {
    assert (not ($file | str starts-with "/")) $"template: ($file) is not relative to the repo"
    (open --raw ($REPO | path join $file)) =~ '@[A-Za-z_]+@'
}

# Files another program writes back into the repo in its own layout, so prettier would fight it on every write.
const PRETTIER_SKIP = [
    # npm and lazy.nvim own their lockfiles
    '-lock\.json$'
    # obs's backup verb writes these back with nu's `to json`
    '^configs/creating/obs/config/(scenes|profiles)/'
    # plasma's backup verb copies kwin's own file back
    '^configs/desktop/plasma/config/kwinoutputconfig\.json$'
]

def prettier-owned [file: string]: nothing -> bool {
    assert ($PRETTIER_SKIP | all { $in != "" }) "prettier-owned: an empty pattern skips every file"
    not (template $file) and ($PRETTIER_SKIP | all {|pattern| $file !~ $pattern })
}

# Fixes first when apply; findings fail, a missing optional tool only warns.
export def gate-tools [apply: bool]: nothing -> record {
    let paths = (walk) ++ (walk-secrets)
    let pick = {|exts| $paths | where { ($in | path parse | get extension) in $exts } | each { rel $in } | sort }
    let sh = $paths | where { shell-script $in } | each { rel $in } | sort
    assert ($sh | is-not-empty) "gate-tools: no shell script in the walk"
    let recipes = $paths | where { pkgbuild $in } | each { rel $in } | sort
    let ruff_cfg = [--config ($REPO | path join .ruff.toml)]
    let stylua_cfg = [--config-path ($FMT_DIR | path join stylua.toml)]
    let prettier_cfg = [--config ($FMT_DIR | path join prettierrc.json)]
    assert ([stylua.toml prettierrc.json] | all {|f| $FMT_DIR | path join $f | path exists }) $"gate-tools: a formatter's config left ($FMT_DIR)"
    let output_lines = {|run| $run.stdout | lines | where ($it | str trim | is-not-empty) }

    # each tool's files, its fix (null: it only checks) and its check, both run only where it is installed; shfmt takes no
    # formatting flag, or it ignores .editorconfig
    let tools = [
        [tool files fix check];
        [shfmt $sh {|files| tool shfmt -w ...$files } {|files|
            let run = tool shfmt -l ...$files
            let failed = if $run.exit_code != 0 and ($run.stderr | str trim | is-not-empty) { [$"shfmt: ($run.stderr | str trim)"] } else { [] }
            ($run.stdout | lines | where $it != "" | each { $"shfmt would reformat ($in)" }) ++ $failed
        }]
        [shellcheck ($sh | where $it not-in $recipes) null {|files|
            let recipes_found = if ($recipes | is-empty) {
                []
            } else {
                do $output_lines (tool shellcheck -f gcc -s bash -e SC2034,SC2154,SC2164 ...$recipes)
            }
            (do $output_lines (tool shellcheck -f gcc ...$files)) ++ $recipes_found
        }]
        [ruff (do $pick [py]) {|files| tool ruff format ...$ruff_cfg ...$files | ignore; tool ruff check ...$ruff_cfg --fix ...$files } {|files|
            let checked = tool ruff check ...$ruff_cfg --output-format=concise ...$files
            let format = nonzero "ruff format --check" (tool ruff format ...$ruff_cfg --check -q ...$files) --stdout
            $format ++ (if $checked.exit_code != 0 {
                $checked.stdout | lines | where {|l| ($l | str trim | is-not-empty) and not ($l | str starts-with "Found") }
            } else { [] })
        }]
        [stylua (do $pick [lua]) {|files| tool stylua ...$stylua_cfg ...$files } {|files|
            nonzero "stylua --check" (tool stylua ...$stylua_cfg --check ...$files) --stdout
        }]
        [prettier ((do $pick [css scss yaml yml md json]) | where {|f| prettier-owned $f })
        {|files| tool prettier --write ...$prettier_cfg ...$files } {|files|
            let run = tool prettier --check ...$prettier_cfg ...$files
            $run.stdout + "\n" + $run.stderr | lines | where {|l| ($l | str starts-with "[warn]") and not ($l | str contains "Code style issues") }
            | each { $"prettier would reformat ($in | split row ' ' | skip 1 | str join ' ')" }
        }]
        [taplo ((do $pick [toml]) | where {|f| not (template $f) }) {|files| tool taplo fmt ...$files } {|files|
            nonzero "taplo fmt --check" (tool taplo fmt --check ...$files) --stdout
        }]
        [$QMLLINT (do $pick [qml]) null {|files| qml-lint $files }]
        [nu (do $pick [nu]) null {|files| nu-check $files }]
    ] | where ($it.files | is-not-empty) | insert installed {|t| which $t.tool | is-not-empty }

    assert equal ($tools.tool | uniq) $tools.tool "gate-tools: a tool listed twice would rewrite the same files"
    assert ($recipes | all { $in in $sh }) "gate-tools: a PKGBUILD that is no shell script reaches no check"
    let notes = $tools | where not installed | each { $"($in.tool): not installed, ($in.files | length) file\(s\) left untouched" }
    let installed = $tools | where installed

    if $apply { $installed | where fix != null | each {|t| do $t.fix $t.files | ignore } | ignore }

    let errexit = $sh | where {|f| ($f | str starts-with "scripts/") and (succeeds test -x ($REPO | path join $f)) }
        | where {|f| let t = open --raw ($REPO | path join $f); not ($t =~ '(?m)^set -euo pipefail\b' or $t =~ '(?m)^# no-errexit: \S') }
        | each { $"($in): executable without 'set -euo pipefail' \(or a '# no-errexit: <reason>' line\)" }

    {findings: (($installed | par-each --keep-order {|t| do $t.check $t.files } | flatten) ++ $errexit), notes: $notes}
}

def palette-expect [theme: path]: nothing -> list {
    let c = open $theme
    let raw = $c.special.background | palette hex-to-rgb
    let bg = $raw | palette condition-bg
    let fg = $c.special.foreground | palette hex-to-rgb
    assert equal ($c.colors | columns | length) 16 $"palette-expect: ($theme) has not 16 slots"
    let slots = [$c.special.foreground] ++ (0..15 | each {|i| $c.colors | get $"color($i)" })

    let accent = $c.colors.color4 | palette hex-to-rgb
    let warn = $accent | palette semantic warn $bg --ratio 3.0
    let semantic = [
        ...([error severe warn ok] | each {|role| $accent | palette semantic $role $bg --ratio 3.0 | palette rgb-to-hex })
        ($warn | palette lightness-apart [($c.colors.color1 | palette hex-to-rgb)] $bg | palette rgb-to-hex)
        ($accent | palette complement | palette rgb-to-hex)
        ($accent | palette accent2-fallback ($c.colors.color1 | palette hex-to-rgb) | palette rgb-to-hex)
        ...([2 3 5 6] | each {|i| $c.colors | get $"color($i)" | palette hex-to-rgb | palette semantic-clear })
    ]

    let base = [
        ($bg | palette rgb-to-hex) ($raw | palette is-light)
        ($bg | palette shade 0.045 | palette rgb-to-hex) (palette mix $bg $fg 0.12 | palette rgb-to-hex)
    ]

    assert equal ($slots | length) 17 $"palette-expect: ($theme) has not the foreground and 16 slots, as the probe sends"
    $base ++ $semantic ++ ($slots | each {|s|
        let rgb = $s | palette hex-to-rgb
        let hsv = $rgb | palette rgb-to-hsv

        [
            ($rgb | palette readable-on $bg | palette rgb-to-hex) ($rgb | palette readable-on $bg --ratio 7 | palette rgb-to-hex)
            ($rgb | palette tone-map | palette rgb-to-hex) ($rgb | palette vivify 0.45 0.55 | palette rgb-to-hex)
            (palette hsv-to-rgb $hsv.0 $hsv.1 $hsv.2 | palette rgb-to-hex) (palette contrast $rgb $bg) ($rgb | palette is-light)
        ]
    })
}

const PALETTE_PROBE_QML = 'import QtQuick
import "@JS@" as P
QtObject {
    Component.onCompleted: {
        try {
            var out = @INPUTS@.map(function(c) {
                var raw = P.hexToRgb(c.special.background), bg = P.conditionBg(raw), fg = P.hexToRgb(c.special.foreground);
                var slots = [c.special.foreground];
                for (var i = 0; i < 16; i++) slots.push(c.colors["color" + i]);
                var accent = P.hexToRgb(c.colors.color4), warn = P.semantic("warn", accent, bg, 3);
                var semantic = ["error", "severe", "warn", "ok"].map(function(role) { return P.rgbToHex(P.semantic(role, accent, bg, 3)); })
                    .concat([P.rgbToHex(P.lightnessApart(warn, [P.hexToRgb(c.colors.color1)], bg)), P.rgbToHex(P.complement(accent)),
                        P.rgbToHex(P.accent2Fallback(accent, P.hexToRgb(c.colors.color1), P.URGENT_APART_MIN_DEG))])
                    .concat([2, 3, 5, 6].map(function(i) { return P.semanticClear(P.hexToRgb(c.colors["color" + i])); }));
                return [P.rgbToHex(bg), P.isLight(raw), P.rgbToHex(P.shade(bg, 0.045)), P.rgbToHex(P.mix(bg, fg, 0.12))]
                    .concat(semantic).concat(slots.map(function(s) {
                        var rgb = P.hexToRgb(s), hsv = P.rgbToHsv(rgb);
                        return [P.rgbToHex(P.readableOn(bg, rgb)), P.rgbToHex(P.readableOn(bg, rgb, 7)),
                            P.rgbToHex(P.toneMap(rgb)), P.rgbToHex(P.vivify(rgb, 0.45, 0.55)),
                            P.rgbToHex(P.hsvToRgb(hsv[0], hsv[1], hsv[2])), P.contrast(rgb, bg), P.isLight(rgb)];
                    }));
            });
            console.warn("probe " + JSON.stringify(out));
        } catch (e) {
            console.warn("probe-error " + e);
        }
        Qt.quit();
    }
}
'

# Compares palette.nu with Palette.js run in qml6, the engine quickshell uses, so rounding differences show.
export def gate-palette []: nothing -> record {
    let themes = $PALETTE_THEMES | each {|t| $REPO | path join themes $"($t).json" }
    let gone = $themes | where {|t| not ($t | path exists) }
    assert ($gone | is-empty) $"gate-palette: no theme ($gone | str join ' ')"
    assert (["@JS@" "@INPUTS@"] | all {|key| $PALETTE_PROBE_QML | str contains $key }) "gate-palette: the probe lost a placeholder"
    let nu_side = {synced: (palette palette-js-sync), expected: ($themes | each { palette-expect $in })}
    let sync = if $nu_side.synced { [] } else { [$"($PALETTE_JS): constants block is stale, run ($PALETTE_NU) js --write"] }
    let qml = which qml6 | get --optional 0.path | default "/usr/lib/qt6/bin/qml"

    if not ($qml | path exists) { return {findings: $sync, notes: ["qml6: not installed, palette.nu against Palette.js not compared"]} }

    let run = tmp-dir-run {|dir|
        let probe = $dir | path join probe.qml
        $PALETTE_PROBE_QML | str replace "@JS@" $"file://($REPO | path join $PALETTE_JS)"
            | str replace "@INPUTS@" ($themes | each { open $in } | to json --raw) | save $probe
        with-env {QT_QPA_PLATFORM: offscreen, QT_FORCE_STDERR_LOGGING: "1"} { ^timeout $PALETTE_TIMEOUT_S $qml $probe | complete }
    }

    let line = $run.stderr | lines | where ($it | str contains "qml: probe ") | get --optional 0
    if $line == null { return {findings: ($sync ++ [$"palette: Palette.js probe failed:\n($run.stderr | str trim)"]), notes: []} }
    let got = $line | split row "qml: probe " | last | from json
    assert (($got | length) == ($themes | length)) $"gate-palette: the probe answered ($got | length) of ($themes | length) themes"

    let diffs = $PALETTE_THEMES | enumerate | each {|t|
        let want = $nu_side.expected | get $t.index
        let have = $got | get $t.index

        if $want == $have { return null }
        let at = $want | zip $have | enumerate | where {|p| $p.item.0 != $p.item.1 } | get --optional 0
        let detail = if $at == null {
            $"length: palette.nu ($want | length) != Palette.js ($have | length)"
        } else {
            $"($at.index): palette.nu ($at.item.0 | to json --raw) != Palette.js ($at.item.1 | to json --raw)"
        }

        $"palette: palette.nu and Palette.js differ on ($t.item), first at probe entry ($detail)"
    } | compact

    {findings: ($sync ++ $diffs), notes: []}
}
