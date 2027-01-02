# One layer's run: load, plan (unchanged modules skipped), apply in dependency order as parallel jobs.

use std/assert
use log.nu *
use state.nu [dir-create LIB_DIR state-dir module-records save-atomic file-lines recorded-hashes]
use platform.nu [platform-load platform-env]
use profile.nu [profile-load]
use options.nu [options-resolve]
use modules.nu [modules-discover modules-graph modules-eval modules-packages-each modules-root-run imports-walk imports-map EVAL_LIB]
use module.nu [agents-installed]
use converge.nu [
    state-read state-path observe-outputs decls-check plan-module json-claims apply-module state-write state-write-ahead
    mode-normal unit-state-holds
]
use secrets.nu [secret-is-plaintext OWNER_WITNESS]
use cause.nu [failure-line cause-from-error cause-from-output cause-text]
use usage.nu [counted]
use proc.nu [succeeds]
use online.nu [pending-is-network]

# %H: the dir the file was found under, so one find stamps every dir, a dir nested in another counted in both
const HASH_STAMP = '%H\t%P %s %T@\n'
# one shell answers for every link source, y or n per line
const LINK_PROBE = 'for f; do if test -e "$f"; then echo y; else echo n; fi; done'
const EXEC_PASSES_MAX = 3
const NOTE_PREFIX = "note:"
const REVERT_VERBS = [link system theme]
# the verbs that run only once the module's packages are installed
const GATED_VERBS = [link system]
# per layer, in its state dir: "<id>: <why>" for each module the last run left pending
const PENDING_FILE = "modules-pending"
export const NIX_FLAGS = [--extra-experimental-features "nix-command flakes"]
const PACKAGES_HINT = "dot apply --packages"
export const PENDING_PACKAGES = "packages missing: "
const WAITS_ON = "waits on "
# a link source can be a dead mount: bound the probe, a timeout counts as gone
const LINK_PROBE_TIMEOUT_S = 2
# pacman -T's exit code when it names what is not installed; any other but 0 is no answer
export const PACMAN_UNMET = 127
const GLOB_META = '[*?\[{]'
# a hung theme verb is killed after this; the run goes on
export const THEME_VERB_TIMEOUT = 60sec
# job recv refuses a wait of nothing
const RECV_WAIT_MIN = 1ms
const CANCEL_PREFIX = "dot-cancel-"
# a killed module's marker dir, bound dir and stream log outlive its run: one this old belongs to no live job
const CANCEL_STALE = 1day
# a module's run result before it ran anything
const RESULT_NONE = {ok: true, pending: null, log: "", outcomes: [], error: null}
# outcomes that leave disk as it was: no dependent planned before them needs evaluating again
const UNCHANGED_KINDS = [skip record forget drift unreadable]
# a planned row of a module outside the graph: one gone from the repo, or one whose mod.nu does not parse
const ROW_OUTSIDE = {
    after: [], deps: [], level: 0, serial: false, lock: null, cfg: {}, options: {}, force: false, pending: null, native: true, skipped: false
    input: "", prev: [], actions: [], error: null
}
const LAYERS = [user system]
const SHA256_HEX_LENGTH = 64
# what a plan may do for a module that declares nothing any more
const UNDECLARED_KINDS = [remove forget disable unmask unmerge undo drift unreadable]

# A stderr line before a slow phase, recorded at DEBUG only so it stays out of the journal and dot log.
export def pipeline-progress [message: string]: nothing -> nothing {
    assert ($message != "") "pipeline-progress: a phase without a name"
    assert ($message !~ '\n') $"pipeline-progress: more than a line: ($message)"
    let level = $env.DOT_LOG? | default INFO | str uppercase
    # DEBUG and TRACE print it through log-debug, WARN and above print nothing
    if $level not-in [TRACE DEBUG WARN ERROR PANIC] { print --stderr $"($env.LOG_TAG? | default dotfiles): ($message)" }
    log-debug $message {kind: progress}
}

# Whether input equals the record, or converged {input, root} while root has not rerun it; a user can't hash root input.
export def input-converged [input: string, recorded: string, converged: any]: nothing -> bool {
    # an empty hash equals the record of a module that never converged
    assert ($input != "") "input-converged: a module without an input hash"
    $input == $recorded or ($recorded != "" and $converged == {input: $input, root: $recorded})
}

def eval-env [ctx: record]: nothing -> record {
    assert ($ctx.layer in $LAYERS) $"eval-env: no layer '($ctx.layer)'"
    assert ($ctx.repo | str starts-with "/") $"eval-env: DOTFILES would be ($ctx.repo), which depends on the working directory"
    platform-env $ctx.platform | merge {DOT_LAYER: $ctx.layer, DOTFILES: $ctx.repo}
}

# Each selected module's detected option values; only: these and their deps.
def detect [ctx: record, modules: table, only: any]: nothing -> record {
    assert ($only == null or ($only | all { $in in $modules.id })) $"detect: no module among ($only | to nuon)"
    let root = if $ctx.layer == "system" { modules-root-run $modules } else { null }

    let wanted = if $only == null { null } else {
        $only ++ ($modules | where id in $only | each {|m| $m.meta.deps ++ ($m.meta.reads? | default []) } | flatten)
    }

    let probing = $modules | where {|m|
        $m.selected and "detect" in $m.native and ($root == null or $m.id in $root) and ($wanted == null or $m.id in $wanted)
    }

    if ($probing | is-empty) { return {} }
    let cfgs = $probing | each {|m| [$m.id ($m.options | items {|k, s| [$k $s.default] } | into record)] } | into record
    let detected = with-env (eval-env $ctx) { modules-eval $probing detect $cfgs [] } | each {|r|
        if not $r.ok { log-warn $"($r.id): detect failed, its options stay unset: ($r.error)" }
        [$r.id ($r.decls | get --optional 0 | default {})]
    } | into record
    assert (($detected | columns | length) == ($probing | length)) "detect: a module without its answer"
    $detected
}

# Expands an app-dirs.conf value as environment.d does: ${HOME}, then ${VAR:-default} from the env.
const APP_DIRS_DEFAULT = '(?<all>\$\{(?<k>[A-Za-z_][A-Za-z0-9_]*):-(?<d>[^}]*)\})'

def app-dirs-expand []: string -> string {
    let text = $in | str replace --all '${HOME}' $nu.home-dir
    assert (($text | str replace --all --regex $APP_DIRS_DEFAULT "") !~ '\$') $"app-dirs-expand: a form only a shell expands: ($text)"
    $text | parse --regex $APP_DIRS_DEFAULT
    | reduce --fold $text {|m, acc| $acc | str replace $m.all ($env | get --optional $m.k | default --empty $m.d) }
}

# The install chain has no environment.d yet: load base/xdg's app dirs; session values win.
def --env app-dirs-load [repo: path]: nothing -> nothing {
    let file = $repo | path join configs base xdg config app-dirs.conf
    if not ($file | path exists) { return }

    let rows = open --raw $file | lines | parse --regex '^(?<k>[A-Za-z_][A-Za-z0-9_]*)=(?<v>.*)$'
    assert equal $rows.k ($rows.k | uniq) $"($file) sets a variable twice"
    assert ($rows.v | all { $in != "" }) $"($file) sets a variable to nothing"

    $rows | where {|e| ($env | get --optional $e.k) == null }
    | each {|e| [$e.k ($e.v | app-dirs-expand)] } | into record
    | load-env
}

# The run context for a layer; --only limits detect to those modules and what they read, the rest stay unset; --found
# hands in what modules-discover answered.
export def --env pipeline-load [repo: path, layer: string, --progress, --only: list<string>, --found: table]: nothing -> record {
    assert ($layer in $LAYERS) $"pipeline-load: no layer '($layer)'"
    if $progress { pipeline-progress $"($layer) layer: reading modules" }
    $env.DOT_LAYER = $layer
    if $layer == "user" { app-dirs-load $repo }
    let platform = span platform {} { platform-load $repo }
    let profile = if $layer == "user" { profile-load } else { null }
    let found = if $found != null { $found } else { span discover {} { modules-discover $repo $platform.groups } }
    assert equal $found.id ($found.id | uniq) "pipeline-load: a module found twice"
    let base = {repo: $repo, layer: $layer, platform: $platform, profile: $profile}
    let detected = span detect {} { detect $base $found $only }
    let resolved = span resolve {} { options-resolve $found $platform $profile $detected }

    if ($resolved.errors | is-not-empty) {
        error make {msg: $"options:\n($resolved.errors | str join "\n")"}
    }

    # the user layer reads every options file, so its load says it for both; a command that loads again says it once
    if $layer == "user" {
        let said = $env.DOT_NOTES_SAID? | default []
        $resolved.notes | where $it not-in $said | each { log-warn $in } | ignore
        $env.DOT_NOTES_SAID = $said ++ $resolved.notes | uniq
    }

    let values = $resolved.rows | each {|r| [$r.id $r] } | into record
    let known = $values | columns
    assert (($resolved.rows | length) == ($found | length)) $"pipeline-load: options of ($resolved.rows | length) modules for ($found | length)"

    let modules = $found | each {|m|
        let row = $values | get $m.id
        # meta.reads: modules whose options it takes without running after or waiting on them
        let named = $m.meta.deps ++ ($m.meta.reads? | default [])
        # no inner closure for the common case: each closure command costs (l-dotfiles-live-debug)
        let deps = if ($named | is-empty) { {} } else {
            $named | where $it in $known | each {|d| [$d ($values | get $d | get values)] } | into record
        }

        $m | insert cfg ($row.values | insert deps $deps) | insert sources $row.sources
    }

    $base | insert modules $modules
}

# The module id of a loaded context; an unknown id names the command that lists them.
export def module-get [ctx: record, id: string]: nothing -> record {
    assert ($ctx.modules | is-not-empty) "module-get: a context without modules"
    let m = $ctx.modules | where id == $id | get --optional 0
    if $m == null { error make {msg: $"no module ($id); dot plan --modules lists them"} }
    $m
}

# The enabled modules that read id's options through cfg.deps (meta.deps, meta.reads) and have one of verbs.
export def module-readers [modules: table, id: string, verbs: list<string>]: nothing -> list<string> {
    assert ($verbs | is-not-empty) $"module-readers: no verb of ($id)'s readers asked for"
    let readers = $modules | where {|m|
        $m.cfg.enable and $id in ($m.meta.deps ++ ($m.meta.reads? | default [])) and ($verbs | any { $in in $m.verbs })
    } | get id
    assert ($id not-in $readers) $"module-readers: ($id) reads its own options through cfg.deps"
    $readers
}

def flatpak-installed []: nothing -> list<string> {
    let listed = ^flatpak list --user --app --columns=application | complete
    if $listed.exit_code != 0 { error make {msg: $"flatpak list exited ($listed.exit_code): ($listed.stderr | str trim)"} }
    $listed.stdout | lines | str trim | where $it != ""
}

def nix-elements []: nothing -> record {
    ^nix ...$NIX_FLAGS profile list --json | from json | get elements
}

# What of kind is installed, null when its tool is absent or the listing fails (warned with --read-only).
export def user-installed [kind: string, --read-only]: nothing -> any {
    assert ($kind in [flatpak nix]) $"user-installed: ($kind) is no user package manager"
    if (which $kind | is-empty) { return null }

    try { match $kind { flatpak => (flatpak-installed), nix => (nix-elements | columns) } } catch {|e|
        let message = $"($kind): listing installed packages failed: (cause-text (cause-from-error $e))"
        if $read_only { log-warn $message } else { fail $message }
        null
    }
}

# The installed nix packages from a nixpkgs commit other than pin.
export def nix-stale [pin: string]: nothing -> list<string> {
    # against any other form every package would read as stale
    assert ($pin | str starts-with "github:NixOS/nixpkgs/") $"nix-stale: ($pin) pins no nixpkgs"
    nix-elements | transpose name element
        | where {|e| let url = $e.element.originalUrl? | default ""; ($url | str starts-with "github:NixOS/nixpkgs/") and $url != $pin }
        | get name
}

# Each module's packages; flatpak and nix only for the user layer, which installs them.
def packages-declared [ctx: record, mods: table]: nothing -> table {
    let user = $ctx.layer == "user"
    let declared = with-env (eval-env $ctx) { modules-packages-each $mods $ctx.platform } | each {|p|
        {id: $p.id, pacman: $p.pacman, flatpak: (if $user { $p.flatpak | columns } else { [] }), nix: (if $user { $p.nix } else { [] })}
    }
    # a module without a row would never be held for its missing packages
    assert ($mods.id | all { $in in $declared.id }) "packages-declared: a module without its packages"
    $declared
}

# The names of one user kind not installed; all when its listing fails (nix-daemon down), so its modules wait.
def user-kind-absent [kind: string, names: list<string>]: nothing -> list<string> {
    assert ("" not-in $names) $"user-kind-absent: a blank ($kind) package"
    if ($names | is-empty) { return [] }
    let listed = user-installed $kind --read-only
    if $listed == null { $names } else { $names | where $it not-in $listed }
}

# The names pacman -T finds unmet, a group counting when any member is installed; every name when pacman fails.
def pacman-absent [names: list<string>]: nothing -> list<string> {
    assert ($names | is-not-empty) "pacman-absent: no name to ask for"
    assert ($names | all { $in !~ '^-|^$' }) $"pacman-absent: pacman reads an option in ($names | str join ' ')"
    let run = with-env {LC_ALL: C} { ^pacman -T ...$names | complete }

    if $run.exit_code not-in [0 $PACMAN_UNMET] {
        log-warn $"pacman: listing missing packages failed: (cause-text (cause-from-output "pacman -T" $run.exit_code $run.stderr))"
        return $names
    }

    let unmet = $run.stdout | lines | where $it != ""
    if ($unmet | is-empty) { return [] }
    # one query for every unmet name that may be a group: -Qg lists "<group> <member>" for those installed
    let groups = ^pacman -Qg ...$unmet | complete | get stdout | lines | each { split row " " | first } | uniq
    $unmet | where $it not-in $groups
}

# What of the declared names is not installed, per kind; without pacman none of its names counts as missing.
export def packages-absent [declared: table]: nothing -> record {
    assert ([pacman flatpak nix] | all { $in in ($declared | columns) }) "packages-absent: a kind of package nobody declared, not even as none"
    let names = {|kind| $declared | get $kind | flatten | uniq }
    let pacman = do $names pacman

    {
        pacman: (if ($pacman | is-empty) or (which pacman | is-empty) { [] } else { pacman-absent $pacman })
        flatpak: (user-kind-absent flatpak (do $names flatpak))
        nix: (user-kind-absent nix (do $names nix))
    }
}

# The result of a module that ran nothing of its own, fields over RESULT_NONE.
def result-bare [id: string, fields: record = {}]: nothing -> record {
    let unknown = $fields | columns | where $it not-in ($RESULT_NONE | columns | append [id notes ms])
    assert ($unknown | is-empty) $"result-bare ($id): nothing reads ($unknown | str join ' ')"
    let result = $RESULT_NONE | merge {id: $id, notes: [], ms: 0} | merge $fields
    assert ($result.ok == ($result.error == null)) $"result-bare ($id): ok is ($result.ok) with the error '($result.error)'"
    $result
}

# A module's cancel marker in dir, empty without one.
def cancel-file [dir: string, id: string]: nothing -> string {
    assert ($id != "") "cancel-file: no module, its marker would be the dir"
    assert not ($id | str contains "+") $"cancel-file: ($id) could share its marker with another module"
    if $dir == "" { "" } else { $dir | path join ($id | str replace --all "/" "+") }
}

# Whether verb's state of the module records outputs.
def outputs-recorded [id: string, verb: string]: nothing -> bool {
    (state-read $id $verb).outputs | is-not-empty
}

# Why each module whose declared packages are not all installed waits: id -> reason, none for the rest.
export def packages-gate [declared: table, absent: record]: nothing -> record {
    assert ([pacman flatpak nix] | all { $in in ($absent | columns) }) "packages-gate: a kind nobody looked for reads as installed"
    assert equal $declared.id ($declared.id | uniq) "packages-gate: a module declared twice"
    let kinds = [pacman flatpak nix] | where {|k| $absent | get $k | is-not-empty }
    if ($kinds | is-empty) { return {} }

    # one id/name row per declared package, filtered in one pass per kind rather than per module
    let gate = $kinds | each {|k| $declared | select id $k | flatten $k | rename id name | where name in ($absent | get $k) } | flatten
        | uniq | group-by id | items {|id, rows| [$id $"($PENDING_PACKAGES)($rows.name | str join ' '); ($PACKAGES_HINT)"] } | into record
    assert ($gate | is-not-empty) "packages-gate: packages are missing and hold no module"
    $gate
}

# Why a ready module is held back, null when it may run; only meta.deps hold it back, a group's order does not.
export def module-held [m: record, done: record]: nothing -> any {
    if $m.pending? != null { return $m.pending }
    let blocked = $m.deps? | default [] | where {|d| ($done | get --optional $d) not-in [null ok] }
    assert ($blocked | all {|d| ($done | get $d) in [pending failed] }) $"module-held: an unknown state among ($done | to nuon)"
    if ($blocked | is-empty) { return null }
    let why = $blocked | each {|d| $"($d) \(($done | get $d)\)" } | str join ", "

    $"($WAITS_ON)($why)"
}

# The modules a held module's "waits on <id> (<state>), ..." names, empty for a hold on its own packages.
def waits-on [why: string]: nothing -> list<string> {
    if not ($why | str starts-with $WAITS_ON) { return [] }
    $why | str substring ($WAITS_ON | str length).. | split row ", " | each { split row " " | first }
}

# The module id of a pending line, "<id>: <why>" as pending-save writes it.
export def pending-id [line: string]: nothing -> string { $line | split row ": " | first }

# The reason of a pending line, what follows its module id.
def pending-why [line: string]: nothing -> string { $line | split row ": " | skip 1 | str join ": " }

# The layer's pending lines after a run; keep: modules a full run never plans (root's early phase), lines kept.
export def pending-lines [
    earlier: list<string>, planned: list<string>, results: table, full: bool, keep: list<string> = []
]: nothing -> list<string> {
    let ids = $results | get --optional id | default []
    assert equal $ids ($ids | uniq) "pending-lines: a module with two results"
    let strays = $ids | where $it not-in $planned
    assert ($strays | is-empty) $"pending-lines: a result nobody planned: ($strays | str join ' ')"
    let ran_ok = $results | where {|r| $r.ok and $r.pending? == null } | get id

    let kept = if $full { $earlier | where {|l| let id = pending-id $l; $id in $keep and $id not-in $planned } } else {
        $earlier | where {|l|
            let named = waits-on (pending-why $l)
            (pending-id $l) not-in $planned and (($named | is-empty) or ($named | any { $in not-in $ran_ok }))
        }
    }

    $kept ++ ($results | where pending? != null | each { $"($in.id): ($in.pending)" }) | uniq
}

export def pending-save [planned: list<string>, results: table, --full, --keep: list<string> = []]: nothing -> nothing {
    let file = state-dir | path join $PENDING_FILE
    let earlier = file-lines $file
    let now = pending-lines $earlier $planned $results $full $keep
    if ($now | is-empty) { rm --force $file } else { $now | to text | save-atomic $file }
    assert (($file | path exists) == ($now | is-not-empty)) $"pending-save: ($file) does not say that ($now | length) modules wait"
}

# The pending lines layer's last run left.
export def pending-layer-lines [layer: string]: nothing -> list<string> {
    assert ($layer in $LAYERS) $"pending-layer-lines: no layer '($layer)'"
    file-lines (with-env {DOT_LAYER: $layer} { state-dir } | path join $PENDING_FILE)
}

# The pending lines both layers' last runs left, the user's first.
export def pending-recorded []: nothing -> list<string> {
    [user system] | each {|layer| pending-layer-lines $layer } | flatten | uniq
}

# Ids of user-layer pending lines no root entry settles: neither root's own nor missing packages (an app open, a user
# module failed, the network).
export def pending-user-only [user: list<string>, root: list<string>]: nothing -> list<string> {
    let rooted = $root | each { pending-id $in }
    $user | where {|l| (pending-id $l) not-in $rooted and not (pending-why $l | str starts-with $PENDING_PACKAGES) }
    | each { pending-id $in } | uniq
}

# Of pending lines, {offline: those waiting on the network, waiting: ids held by them, however many holds away}.
export def pending-network [lines: list<string>]: nothing -> record {
    let rows = $lines | each {|l| {id: (pending-id $l), why: (pending-why $l), line: $l} }
    let offline = $rows | where { pending-is-network $in.why }
    mut held = $offline.id
    mut waiting = []

    loop {
        let known = $held
        let more = $rows | where {|r| $r.id not-in $known and (waits-on $r.why | any { $in in $known }) } | get id

        if ($more | is-empty) { break }
        $held = $held ++ $more
        $waiting = $waiting ++ $more
    }

    let both = $offline.id | where $it in $waiting
    assert ($both | is-empty) $"pending-network: waits on the network and on another module at once: ($both | str join ' ')"

    {offline: $offline.line, waiting: ($waiting | uniq)}
}

# Each dir's files with size and mtime, sorted, from one find.
def stamps [dirs: list<string>]: nothing -> record {
    # find without a dir walks the working directory
    assert ($dirs | is-not-empty) "stamps: no dir"
    assert ($dirs | all { $in starts-with "/" }) "stamps: a dir depends on the working directory"
    let found = ^find ...$dirs -type f -not -name '*.log' -not -name '*.test.nu' -not -name '*.test.sh' -printf $HASH_STAMP | lines
        | split column "\t" dir entry | group-by dir
    let entries = {|d| $found | get --optional $d | default [] | get --optional entry | default [] | sort | str join "\n" }
    let stamped = $dirs | each {|d| [$d (do $entries $d)] } | into record
    assert (($stamped | columns | length) == ($dirs | uniq | length)) "stamps: a dir without its stamp"
    $stamped
}

# Whether each link source exists, in one bounded probe; on a timeout (a dead mount) each alone, timeout is gone.
export def links-alive [sources: list<string>]: nothing -> record {
    if ($sources | is-empty) { return {} }
    assert ("" not-in $sources) "links-alive: a link without a source"
    let batch = do { ^timeout $LINK_PROBE_TIMEOUT_S sh -c $LINK_PROBE probe ...$sources } | complete
    let answers = $batch.stdout | lines

    let alive = if $batch.exit_code == 0 and ($answers | length) == ($sources | length) { $answers | each { $in == "y" } } else {
        $sources | each {|s| succeeds timeout $LINK_PROBE_TIMEOUT_S test -e $s }
    }

    # zip drops what has no partner, and a source would read as unknown
    assert (($alive | length) == ($sources | length)) $"links-alive: ($alive | length) answers for ($sources | length) sources"
    $sources | zip $alive | into record
}

# The lib's stamp narrowed to what module evaluation loads, so an edit to bench.nu or the cli re-runs no module.
export def lib-stamp [stamp: string, dirs: list<string>]: nothing -> string {
    let seeds = $EVAL_LIB | each {|f| $LIB_DIR | path join $f }
    assert ($seeds | all { path exists }) $"lib-stamp: EVAL_LIB names a file that is gone: ($EVAL_LIB | str join ' ')"
    let mods = $dirs | each { path join mod.nu } | where ($it | path exists)
    let loaded = $seeds ++ (imports-walk ($seeds ++ $mods)) | where ($it | str starts-with $"($LIB_DIR)/") | each { path relative-to $LIB_DIR } | uniq
    assert ("module.nu" in $loaded) "lib-stamp: no module imports module.nu, the walk read nothing"
    $stamp | lines | where {|l| ($l | split row " " | first) in $loaded } | str join "\n"
}

# The mapped dirs (dir -> true) a file sits under, nearest first.
def dirs-mapped-over [file: string, mapped: record]: nothing -> list<string> {
    # its parents would never reach the root
    assert ($file | str starts-with "/") $"dirs-mapped-over: ($file) is not absolute"
    mut owners = []
    mut dir = $file | path dirname

    while $dir != "/" {
        if ($mapped | get --optional $dir | default false) { $owners = $owners | append $dir }
        $dir = $dir | path dirname
    }

    $owners
}

# The mapped dirs each importing file of the map sits under, nested module dirs all of them: dir -> files.
def imports-by-dir [map: record, mapped: record]: nothing -> record {
    assert ($mapped | is-not-empty) "imports-by-dir: no dir to sort the imports by"
    $map | columns | each {|f| dirs-mapped-over $f $mapped | each {|d| {dir: $d, file: $f} } }
    | flatten | group-by dir | items {|d, rows| [$d $rows.file] } | into record
}

# The map grown by every file it reaches outside the mapped dirs and the lib, one grep a depth, so no walk greps a file
# again per module importing it (151 walks, 200 ms of a plan); such a file importing nothing maps to none.
export def imports-closed [map: record, mapped: record]: nothing -> record {
    mut closed = $map
    mut found = $map | values | flatten

    loop {
        let known = $closed
        let todo = $found | uniq | where {|f|
            (($known | get --optional $f) == null and not ($f | str starts-with $LIB_DIR)
                and (dirs-mapped-over $f $mapped | is-empty) and ($f | path exists))
        }

        if ($todo | is-empty) { break }
        let read = imports-map $todo
        $closed = $closed | merge ($todo | each {|f| [$f ($read | get --optional $f | default [])] } | into record)
        assert (($closed | columns | length) > ($known | columns | length)) $"imports-closed: reads the same files forever: ($todo | first)"
        $found = $read | values | flatten
    }

    assert (($closed | columns | length) >= ($map | columns | length)) "imports-closed: lost a file of the map"
    $closed
}

# Imports outside the module's dir, followed transitively, so a change there re-runs the module. by_dir: imports-by-dir;
# map: imports-closed, a file of a mapped dir missing from it imports nothing.
export def imports-outside [dir: path, by_dir: record, map: record]: nothing -> list<string> {
    # it is compared as a prefix with a slash behind it
    assert ($dir =~ '^/.*[^/]$') $"imports-outside: '($dir)' is no module's dir"
    mut seen = []
    mut todo = $by_dir | get --optional $dir | default []

    while ($todo | is-not-empty) {
        let file = $todo | first
        $todo = $todo | skip 1

        let found = $map | get --optional $file | default []
            | where {|f| not ($f | str starts-with $"($dir)/") and not ($f | str starts-with $LIB_DIR) and $f not-in $seen and ($f | path exists) }

        $seen = $seen ++ $found
        $todo = $todo ++ $found
    }

    $seen | sort
}

# Name, size and mtime of each input path or glob match as nuon; an unreadable path (a nas link while the nas is
# down) counts as missing, never a crash.
def stat [repo: path, paths: list<string>]: nothing -> string {
    assert ("" not-in $paths) "stat: a blank input would stand for the whole repo"
    assert ($repo | str starts-with "/") $"stat: ($repo) depends on the working directory"
    if ($paths | is-empty) { return "" }

    # glob walks a literal dir's whole tree (~/projects) to return the one path, so only a pattern is globbed
    let found = $paths | each {|p| if ($p | str starts-with "/") or ($p | str starts-with "~") { $p | path expand } else { $repo | path join $p } }
        | each {|p| if $p =~ $GLOB_META { try { glob $p } catch { [] } } else if ($p | path exists) { [$p] } else { [] } } | flatten | uniq

    if ($found | is-empty) { return "" }
    $found | each {|f| try { ls --directory --full-paths $f | get 0 | select name size modified } catch { {name: $f} } } | to nuon
}

def outputs-clean [outputs: list<record>, seen: record]: nothing -> bool {
    assert (("paths" in $seen) and ("units" in $seen)) "outputs-clean: nothing was observed"
    $outputs | all {|o|
        let obs = $seen.paths | get --optional $o.target

        match $o.kind {
            "file" => ($obs.hash? == $o.hash and (mode-normal $obs.mode?) == (mode-normal $o.mode))
            "link" => ($obs.link? == $o.source)
            "exec" | "step" => ($o.source == null or ($o.source | path exists))
            "unit" => (unit-state-holds ($o.state? | default enabled) ($seen.units | get --optional $o.target))
            # an owned merge is no output of its own: the module's inputs decide whether it merges again
            _ => true
        }
    }
}

# What modules other than except hold, {targets keys}: a planned one's declarations (eval-plan's claims of this run, as
# {id targets keys}), any other's record (fresh, failed, outside this run).
export def claims-others [verb: string, planned: list<record>, except: list<string>]: nothing -> record {
    assert ($except | is-not-empty) "claims-others: every module is another, none asks"
    let alongside = $planned | where id not-in $except
    let records = module-records --verb $verb --except ($except ++ $alongside.id)
        | each {|r| {id: $r.id, outputs: ($r.record.outputs? | default [])} }

    let keys = $alongside | get --optional keys | default [] | append ($records | each {|r| json-claims $r.id $r.outputs }) | flatten
    let own = $keys | where {|k| $k.id in $except } | get id | uniq
    assert ($own | is-empty) $"claims-others: ($own | str join ' ') would yield its keys to itself"
    {
        targets: ($alongside | get --optional targets | default []
            | append ($records | each { $in.outputs | get --optional target | default [] }) | flatten | uniq)
        keys: $keys
    }
}

# prev: each module's recorded outputs by id; recorded: recorded-hashes; known: what pipeline-plan already observed of the
# previous outputs; claims: those of modules planned before, so a replan forgets what they now declare; settled: the
# recorded outputs of the unchanged modules planned beside these, {id decls}.
const EVAL_DEFAULTS = {
    verb: "", args: [], prev: {}, force: false, recorded: {}, known: {paths: {}, units: {}}, claims: [], settled: []
}

# the user layer's two verbs that own files side by side; apply is none, it repeats theirs
const VERB_SIBLINGS = {link: theme, theme: link}

# What the other of a module's link and theme verb holds: a file that moved between them stays with the one that has it.
def sibling-targets [verb: string]: nothing -> list<string> {
    let sibling = $VERB_SIBLINGS | get --optional $verb
    assert ($sibling != $verb) $"sibling-targets: ($verb) would never remove what it dropped"
    if $sibling == null { return [] }
    let targets = module-records --verb $sibling | each { $in.record.outputs? | default [] | get --optional target | default [] } | flatten | uniq
    assert ("" not-in $targets) $"sibling-targets: a ($sibling) record holds an output without a target"
    $targets
}

# Why each evaluated module sharing a file, link or unit with another cannot be planned, id -> reason: each would write
# its own version over the other's on every apply. declared, settled: {id decls}; a unit both want in one state is shared.
export def target-clashes [declared: list<record>, settled: list<record>]: nothing -> record {
    let evaluated = $declared | each { $in.id }
    assert ($settled | all { $in.id not-in $evaluated }) "target-clashes: a module both evaluated and settled clashes with itself"
    let rows = $declared ++ $settled | each {|m|
        $m.decls | where kind in [file link unit] | each {|d| {id: $m.id, target: $d.target, state: $d.state?} } | uniq
    } | flatten

    let shared = $rows | get --optional target | default [] | uniq --repeated
    if ($shared | is-empty) { return {} }
    let clashes = $rows | where target in $shared | group-by target | items {|target, by|
        let ids = $by.id | uniq
        # null is a file's or link's state: two of them always clash
        if ($ids | length) > 1 and (null in $by.state or ($by.state | uniq | length) > 1) { {target: $target, ids: $ids} }
    } | compact

    $evaluated | each {|id|
        let mine = $clashes | where {|c| $id in $c.ids }
        if ($mine | is-not-empty) {
            let named = $mine | each {|c| $"($c.target) \(($c.ids | str join ' and ')\)" } | str join ", "
            [$id $"declared by two modules, each apply would undo the other's: ($named); drop it from one"]
        }
    } | compact | into record
}

# Evaluates options.verb for mods and plans each; options lies over EVAL_DEFAULTS.
export def eval-plan [ctx: record, mods: table, options: record]: nothing -> table {
    let unknown = $options | columns | where $it not-in ($EVAL_DEFAULTS | columns)
    assert ($unknown | is-empty) $"eval-plan: no option ($unknown | str join ', ')"
    let options = $EVAL_DEFAULTS | merge $options
    assert ($options.verb | is-not-empty) "eval-plan: no verb"
    let verb = $options.verb
    let prev = $options.prev
    let unread = $mods.id | where $it not-in ($prev | columns)
    assert ($unread | is-empty) $"eval-plan ($verb): planned without what they own, it would stay on disk: ($unread | str join ' ')"
    assert equal $mods.id ($mods.id | uniq) $"eval-plan ($verb): a module twice"

    let on = $mods | where cfg.enable
    let off = $mods | where not $it.cfg.enable | each {|m| {id: $m.id, ok: true, decls: [], error: null} }

    let evaluated = if ($on | is-empty) { [] } else {
        let cfgs = $on | each {|m| [$m.id $m.cfg] } | into record
        span eval {verb: $verb} { with-env (eval-env $ctx) { modules-eval $on $verb $cfgs $options.args } }
    }
        | append $off
        | each {|e|
            if not $e.ok { $e } else {
                try { decls-check $e.id $e.decls; $e } catch {|err| $e | merge {ok: false, decls: [], error: $err.msg} }
            }
        }
    assert (($evaluated | length) == ($mods | length)) $"eval-plan ($verb): ($evaluated | length) answers for ($mods | length) modules"

    let decls = $evaluated | get decls | flatten
    let declared = $evaluated | where ok
    let own = $declared | each {|r| {id: $r.id, targets: ($r.decls | get --optional target | default [] | uniq), keys: (json-claims $r.id $r.decls)} }
    # an orphan that another module declares or records is that module's now
    let orphaned = $declared | each {|r|
        $prev | get $r.id | get --optional target | default [] | where $it not-in ($r.decls | get --optional target | default [])
    } | flatten | uniq
    # a json key a module stops setting on a file it still declares may be another's now, as an orphan may
    let dropping = $own | any {|c|
        $prev | get $c.id | where kind? == json and target in ($c.keys | get --optional target | default []) | any {|o|
            $o.keys? | default [] | any {|k| $k.path not-in ($c.keys | where target == $o.target | get path) }
        }
    }
    let clashes = target-clashes $declared $options.settled
    let others = if ($orphaned | is-empty) and not $dropping { {targets: [], keys: []} } else { claims-others $verb $options.claims $declared.id }
    let sibling_targets = if ($orphaned | is-empty) { [] } else { sibling-targets $verb }
    let all_targets = ($own | get --optional targets | default [] | flatten) ++ ($others.targets ++ $sibling_targets | where $it in $orphaned) | uniq
    let claimed_keys = ($own | get --optional keys | default [] | flatten) ++ $others.keys
    let own_by = $own | each {|c| [$c.id $c] } | into record
    let olds = $prev | values | flatten
    let seen = span observe {} { observe-outputs ($decls ++ $olds) $ctx.layer $options.known }

    $evaluated | each {|r|
        if not $r.ok { return {id: $r.id, actions: [], error: $r.error, claims: null} }
        let clash = $clashes | get --optional $r.id
        if $clash != null { return {id: $r.id, actions: [], error: $clash, claims: ($own_by | get $r.id)} }
        try {
            let actions = plan-module $r.id $r.decls {
                prev: ($prev | get $r.id), seen: $seen, recorded: $options.recorded, repo: $ctx.repo, force: $options.force
                targets: $all_targets, keys: $claimed_keys
            }
            {id: $r.id, actions: $actions, error: null, claims: ($own_by | get $r.id)}
        } catch {|err| {id: $r.id, actions: [], error: $"plan: ($err.msg)", claims: null} }
    }
}

# A hash of every file's name and content under dir; an empty dir (a submodule half set up) globs no files.
def files-stamp [dir: path]: nothing -> string {
    # a dir that is missing globs to the same stamp as an empty one
    assert ($dir | path exists) $"files-stamp: no ($dir)"
    glob ($dir | path join "**" "*") --no-dir | sort
    | each {|f| $"($f | path relative-to $dir) (open --raw $f | hash sha256)" } | str join "\n" | hash sha256
}

# The secrets' stamp: root hashes DOTFILES_SECRETS' content (a fresh dir each run), a user git's index of keys/ (60M,
# too much to hash).
export def secrets-stamp [repo: path]: nothing -> string {
    assert ($repo | str starts-with "/") $"secrets-stamp: ($repo) depends on the working directory"
    let dir = $env.DOTFILES_SECRETS? | default ""
    if $dir != "" and ($dir | path exists) { return (files-stamp $dir) }
    let secrets = $repo | path join configs secrets
    let keys = $secrets | path join keys

    if not ($keys | path exists) { return "" }
    # without its own .git, git -C answers for the enclosing repo, where keys/ is one gitlink: the stamp never moves
    if not ($secrets | path join .git | path exists) { return (files-stamp $keys) }
    # git's view, not size and mtime: backup rewrites keys after every apply, mostly with the content they had
    let index = ^git -C $secrets ls-files -s -- keys | complete
    let changed = ^git -C $secrets status --porcelain=v1 -z --no-renames --untracked-files=all -- keys | complete

    if $index.exit_code != 0 or $changed.exit_code != 0 { return (files-stamp $keys) }

    let edits = $changed.stdout | split row (char nul) | where ($it | str length) > 3 | each { str substring 3.. } | sort
        | each {|f|
            let file = $secrets | path join $f
            if ($file | path type) == "file" { $"($f) (open --raw $file | hash sha256)" } else { $"($f) gone" }
        }

    [$index.stdout] ++ $edits | str join "\n" | hash sha256
}

# Modules gone from the repo with outputs in verb's state; a gone group dir (secrets not checked out) is left alone.
export def modules-gone [ctx: record, verb: string]: nothing -> list<string> {
    assert ($ctx.modules | is-not-empty) "modules-gone: without modules every record would read as gone, and be removed"
    assert ($verb in $REVERT_VERBS) $"modules-gone: ($verb) has nothing to revert"
    module-records --verb $verb --except $ctx.modules.id
    | where {|r|
        let group = $ctx.repo | path join configs ($r.id | path split | first)
        ($r.record.outputs? | default [] | is-not-empty) and ($group | path exists)
    }
    | get id
}

# A gone module's row as unlink plans it; targets or json keys another module holds (claims-others) are forgotten, not
# removed.
def module-gone-row [ctx: record, id: string, verb: string, force: bool, recorded: record, others: record]: nothing -> record {
    let prev = (state-read $id $verb).outputs
    assert ($verb in $REVERT_VERBS) $"module-gone-row: ($verb) of ($id) has nothing to revert"
    assert ($prev | is-not-empty) $"module-gone-row: ($id) left nothing of its ($verb)"
    let seen = observe-outputs $prev $ctx.layer
    let planned = try {
        let options = {
            prev: $prev, seen: $seen, recorded: $recorded, repo: $ctx.repo, force: $force, targets: $others.targets, keys: $others.keys
        }
        {actions: (plan-module $id [] $options), error: null}
    } catch {|e| {actions: [], error: $"plan: ($e.msg)"} }
    let written = $planned.actions | where kind not-in $UNDECLARED_KINDS | get target
    assert ($written | is-empty) $"module-gone-row: ($id) is gone, and its plan writes ($written | str join ' ')"
    let dir = $ctx.repo | path join configs $id
    $ROW_OUTSIDE | merge {id: $id, dir: $dir, force: $force, prev: $prev, actions: $planned.actions, error: $planned.error}
}

# The installed version of each named package; a group or a package not installed has none.
def package-versions [names: list<string>]: nothing -> record {
    if ($names | is-empty) or (which pacman | is-empty) { return {} }
    assert ($names | all { $in !~ '^-|^$' }) $"package-versions: pacman reads an option in ($names | str join ' ')"
    ^pacman -Q ...$names | complete | get stdout | lines | parse "{name} {version}" | each {|p| [$p.name $p.version] } | into record
}

# Plans verb for ids (all when empty), skipping unchanged modules; --revert-all reverts disabled and gone ones anyway.
export def pipeline-plan [
    ctx: record, verb: string, ids: list<string>, force: bool, args: list = []
    --packages-unchecked, --revert-all, --converged: record, --progress
]: nothing -> table {
    assert ($verb != "") "pipeline-plan: no verb"
    assert ((is-admin) or ($env.DOT_LAYER? | default user) == $ctx.layer) $"pipeline-plan: reads another layer's records than the ($ctx.layer)'s"
    assert ($ids == ($ids | uniq)) $"pipeline-plan: a module named twice: ($ids | str join ' ')"
    for id in $ids { module-get $ctx $id | ignore }
    let converged = $converged | default {}
    let broken = $ctx.modules | where {|m| $m.broken and (($ids | is-empty) or $m.id in $ids) }

    if ($ids | is-not-empty) and ($broken | is-not-empty) {
        error make {msg: $"($broken.id | str join ', '): mod.nu does not parse"}
    }

    let active = $ctx.modules | where {|m| $verb in $m.verbs and $m.cfg.enable and (($ids | is-empty) or $m.id in $ids) }
    let reverts = $verb in $REVERT_VERBS
    let reverting = ($ids | is-empty) or $revert_all

    let retired = if not $reverts { [] } else {
        $ctx.modules | where {|m|
            (not $m.cfg.enable and not $m.broken and $verb in $m.native and ($reverting or $m.id in $ids)
                and (outputs-recorded $m.id $verb))
        }
    }

    if $progress { pipeline-progress $"($ctx.layer) layer: checking (counted ($active | length) module)" }
    let graph = span graph {} { modules-graph $ctx.repo ($active ++ $retired) }

    let olds = span state {} { $graph | where $verb in $it.native | par-each --keep-order {|m|
        let prev = state-read $m.id $verb
        {m: $m, prev: $prev, outside: ($prev.outputs | where kind in [file link] and source != null and not ($it.source | str starts-with $m.dir))}
    } }

    # the lib's own imports outside it (the wallust palette) count for every module
    let import_dirs = [$LIB_DIR] ++ ($olds | each { $in.m.dir })
    let stamped = stamps $import_dirs
    let unstamped = $olds | each { $in.m.dir } | where {|d| ($stamped | get $d) == "" }
    assert ($unstamped | is-empty) $"pipeline-plan: an edit there would re-run nothing: ($unstamped | str join ' ')"
    # a link depends only on its source existing; the probe is bounded, a stat() on a dead autofs mount blocks
    let alive = links-alive ($olds | each { $in.outside } | flatten | where kind == link | get --optional source | default [] | uniq)
    let mapped = $import_dirs | each {|d| [$d true] } | into record
    let import_map = span imports {} { imports-closed (imports-map $import_dirs) $mapped }
    let importing = imports-by-dir $import_map $mapped
    let lib_imported = imports-outside $LIB_DIR $importing $import_map | each {|f| $"($f) (open --raw $f | hash sha256)" } | str join "\n"

    let global = [
        (lib-stamp ($stamped | get $LIB_DIR) ($olds | each { $in.m.dir })) $lib_imported
        ($ctx.platform.facts | to nuon) ($ctx.profile.capabilities? | default [] | to nuon)
        (secret-is-plaintext ($ctx.repo | path join $OWNER_WITNESS)) $verb ($args | to nuon)
        # sync's backup rewrites keys/ every run: a theme verb reads none, so that churn must not re-run its reloads
        (if $verb == "theme" { "" } else { secrets-stamp $ctx.repo })
        # skills-link and mcp-servers serve only the agents installed: one installed or removed re-runs the link layer
        (if $ctx.layer == "user" { agents-installed | str join " " } else { "" })
    ] | str join "\n"

    let imports = $olds | each {|o| {id: $o.m.id, files: (imports-outside $o.m.dir $importing $import_map)} }
    # a shared import (the wallust palette) is hashed once, not once per module importing it
    let import_hashes = $imports | get files | flatten | uniq | each {|f| [$f (open --raw $f | hash sha256)] } | into record
    let imports_by = $imports | each {|i| [$i.id $i.files] } | into record
    # a package upgrade re-evaluates the modules declaring it: one query for every module's own packages
    let versions = span versions {} { package-versions ($olds | each {|o| $o.m.meta.packages.pacman ++ $o.m.meta.packages.native } | flatten | uniq) }

    let natives = span inputs {} { $olds | par-each --keep-order {|o|
        let m = $o.m
        let packaged = $m.meta.packages.pacman ++ $m.meta.packages.native | each {|n| $"($n) ($versions | get --optional $n)" } | str join "\n"
        let outside = $o.outside
        # most modules have no outside outputs and no imports: skip their closures, each costs (l-dotfiles-live-debug)
        let links = if ($outside | is-empty) { "" } else {
            $outside | where kind == link | get source | each {|s| $"($s) ($alive | get $s)" } | str join "\n"
        }

        let imports = $imports_by | get $m.id
        let imported = if ($imports | is-empty) { "" } else { $imports | each {|f| $"($f) ($import_hashes | get $f)" } | str join "\n" }
        let sources = if ($outside | is-empty) { [] } else { $outside | where kind == file | get source }
        let input = [
            $global ($stamped | get $m.dir) $imported ($m.cfg | to nuon)
            (stat $ctx.repo ($m.meta.inputs? | default [])) (stat $ctx.repo $sources) $links $packaged
        ] | str join "\n" | hash sha256

        # volatile names machine state a link or system verb reads; a theme renders the palette, which input records
        {id: $m.id, prev: $o.prev, input: $input, volatile: ($verb != "theme" and ($m.meta.volatile? | default false))}
    } }

    let prev_targets = $natives | get prev.outputs | flatten
    let before = span observe {} { observe-outputs $prev_targets $ctx.layer }

    let fresh = $natives | where {|n|
        (not $force and not $n.volatile and $n.id not-in $retired.id
            and (input-converged $n.input $n.prev.input ($converged | get --optional $n.id))
            and (outputs-clean $n.prev.outputs $before))
    } | get id
    let baseless = $natives | where id in $fresh and prev.input == "" | get id
    assert ($baseless | is-empty) $"pipeline-plan: skips what never converged: ($baseless | str join ' ')"

    let to_eval = $graph | where {|m| $verb in $m.native and $m.id not-in $fresh }
    if $progress and ($to_eval | is-not-empty) { pipeline-progress $"($ctx.layer) layer: evaluating (counted ($to_eval | length) "changed module")" }
    let prev = $natives | each {|n| [$n.id $n.prev.outputs] } | into record
    # nothing writes a record until the apply: one read serves every plan here
    let recorded = recorded-hashes
    let settled = $natives | where id in $fresh | each {|n| {id: $n.id, decls: $n.prev.outputs} }
    let planned = eval-plan $ctx $to_eval {
        verb: $verb, args: $args, prev: $prev, force: $force, recorded: $recorded, known: $before, settled: $settled
    }
    assert (($planned | length) == ($to_eval | length)) $"pipeline-plan: ($planned | length) plans for ($to_eval | length) modules"
    let gated = $to_eval | where id not-in $retired.id

    let waiting = if $verb not-in $GATED_VERBS or $packages_unchecked or ($gated | is-empty) { {} } else {
        span packages {} { let declared = packages-declared $ctx $gated; packages-gate $declared (packages-absent $declared) }
    }
    let strays = $waiting | columns | where $it not-in $gated.id
    assert ($strays | is-empty) $"pipeline-plan: holds a module that needs no package now: ($strays | str join ' ')"

    let natives_by = $natives | each {|n| [$n.id $n] } | into record
    let planned_by = $planned | each {|p| [$p.id $p] } | into record

    let rows = $graph | each {|m|
        let native = $natives_by | get --optional $m.id
        let row = {
            id: $m.id, dir: $m.dir, meta: $m.meta, after: $m.after, deps: $m.meta.deps, level: $m.level, serial: $m.meta.serial
            lock: $m.meta.lock, cfg: $m.cfg, options: $m.options, force: $force, pending: null
        }

        if $native == null {
            $row | merge {native: false, skipped: false, input: "", prev: [], actions: [], error: null}
        } else if $m.id in $fresh {
            $row | merge {native: true, skipped: true, input: $native.input, prev: $native.prev.outputs, actions: [], error: null}
        } else {
            let p = $planned_by | get $m.id
            $row | merge {
                native: true, skipped: false, input: $native.input, prev: $native.prev.outputs, actions: $p.actions
                error: $p.error, pending: ($waiting | get --optional $m.id), claims: $p.claims
            }
        }
    }
    assert (($rows | length) == ($graph | length)) $"pipeline-plan: ($rows | length) rows for ($graph | length) modules"

    # a module still in the repo that no longer has the verb plans its recorded outputs as a gone one does
    let dropped = if not $reverts { [] } else {
        $ctx.modules | where {|m|
            (not $m.broken and $verb not-in $m.native and ($reverting or $m.id in $ids)
                and (outputs-recorded $m.id $verb))
        } | get id
    }

    let gone = (if $reverts and $reverting { modules-gone $ctx $verb } else { [] }) ++ $dropped

    let claims = $planned | each { $in.claims } | compact
    # every gone id excepted: one gone module's record never holds a target for another
    let others = if ($gone | is-empty) { {targets: [], keys: []} } else {
        claims-others $verb $claims $gone | update targets {|o| $o.targets ++ (sibling-targets $verb) | uniq }
    }

    let outside = $gone | each {|id| module-gone-row $ctx $id $verb $force $recorded $others }
    let unparsed = $broken | where selected | each {|m| $ROW_OUTSIDE | merge {id: $m.id, dir: $m.dir, error: "mod.nu does not parse"} }
    let plan = $rows ++ $outside ++ $unparsed
    # pipeline-apply keeps its state by id
    assert (($plan | get --optional id | uniq | length) == ($plan | length)) $"pipeline-plan ($verb): a module planned twice"
    $plan
}

# Applies a module's actions, evaluating it again after an exec created something, up to EXEC_PASSES_MAX passes.
# claims: every planned module's (eval-plan), so planning it again forgets what another one declares.
def native-run [ctx: record, m: record, verb: string, args: list, claims: list<record>]: nothing -> record {
    assert $m.native $"native-run: ($m.id) has no ($verb) of its own"
    assert ($m.pending? == null) $"native-run: ($m.id) is held, ($m.pending?)"
    let replan = {|prev|
        let options = {
            verb: $verb, args: $args, prev: {$m.id: $prev}, force: ($m.force? | default false), recorded: (recorded-hashes), claims: $claims
        }
        eval-plan $ctx [$m] $options | first
    }

    # planned before a dependency changed something this run: evaluated again on what that made (d2launcher's LoD base)
    mut actions = if not ($m.replan? | default false) { $m.actions } else {
        let again = do $replan $m.prev

        if $again.error != null {
            # its record may still say converged, and next run nothing replans it: cleared, so that run evaluates it
            let file = state-path $m.id $verb
            if ($file | path exists) { state-read $m.id $verb | update input "" | to nuon | save-atomic $file }
            error make {msg: $again.error}
        }

        $again.actions
    }

    mut prev = $m.prev
    mut outcomes = []
    mut pass = 1

    loop {
        let current = $actions
        state-write-ahead $m.id $verb $current $prev
        let done = with-env (platform-env $ctx.platform) { apply-module $current $m.dir $ctx.layer }

        $outcomes = $outcomes ++ $done
        let ran = $done | where {|o|
            $o.kind in [exec step] and $o.ok and $o.pending == null and $o.decl.creates? != null and ($o.decl.creates | path exists)
        }

        let failed = $done | where not ok
        let waiting = $done | where pending != null

        if ($ran | is-empty) or ($failed | is-not-empty) or $pass >= $EXEC_PASSES_MAX {
            # a pending action did not run: the next apply plans the module again
            let converged = ($ran | is-empty) and ($failed | is-empty) and ($waiting | is-empty)
            if ($ran | is-not-empty) and ($failed | is-empty) {
                log-warn $"($m.id): still running ($ran.target | str join ', ') after ($pass) passes, evaluated again next run"
            }

            state-write $m.id $verb (if $converged { $m.input } else { "" }) $actions $done $prev
            break
        }

        state-write $m.id $verb "" $actions $done $prev
        $prev = (state-read $m.id $verb).outputs
        $pass += 1
        log-info $"($m.id): pass ($pass) after ($ran.target | str join ', ')" {kind: pass}
        let again = do $replan $prev
        if $again.error != null { error make {msg: $again.error} }
        # steps and plain execs plan on every pass; one that already went through this run does not run again, but
        # stays as a skip so state-write keeps its record (key, undo, creates) instead of dropping it
        let through = $outcomes | where {|o| $o.kind in [step exec] and $o.ok and $o.pending == null } | get target
        $actions = $again.actions | each {|a| if $a.kind in [step exec] and $a.target in $through { $a | update kind skip } else { $a } }
    }

    assert ($pass <= $EXEC_PASSES_MAX) $"native-run: ($m.id) ran ($pass) passes, at most ($EXEC_PASSES_MAX)"
    let strangers = $outcomes | where module != $m.id | get module | uniq
    assert ($strangers | is-empty) $"native-run: ($m.id) answers for ($strangers | str join ' ')"
    let failed = $outcomes | where not ok
    let waiting = $outcomes | where pending != null | get pending | uniq
    let kept = $actions | where kind == drift | each {|a| $"kept ($a.target): ($a.reason); dot module adopt it or apply --force" }
    let status = {|o| if not $o.ok { $": ($o.error)" } else if $o.pending != null { $": pending, ($o.pending)" } else { "" } }
    let notes = {|o| $o.output | lines | where ($it | str trim | str starts-with $NOTE_PREFIX) | each { $"  ($in)" } }
    let lines = $outcomes | each {|o| [$"($o.kind) ($o.target)(do $status $o)"] ++ (do $notes $o) } | flatten

    {
        ok: ($failed | is-empty)
        pending: (if ($waiting | is-empty) { null } else { $waiting | str join "; " })
        log: ($lines ++ $kept | str join "\n")
        outcomes: $outcomes
        error: ($failed | get --optional 0.error)
    }
}

def module-run [ctx: record, m: record, verb: string, args: list, claims: list<record>]: nothing -> record {
    assert ($m.id != "") "module-run: a module without an id"
    let start = date now

    let result = with-env {DOTFILES_MODULE: $m.id, DOT_VERB: $verb} {
        span $m.id {module: $m.id, verb: $verb} {
            if not $m.native or ($m.skipped and not ($m.replan? | default false)) {
                $RESULT_NONE
            } else if $m.error != null and not ($m.replan? | default false) {
                # a replan evaluates it again: its error may have been the missing thing the dependency just made
                $RESULT_NONE | merge {ok: false, error: $m.error}
            } else {
                try { native-run $ctx $m $verb $args $claims } catch {|e|
                    $RESULT_NONE | merge {ok: false, error: (cause-text (cause-from-error $e))}
                }
            }
        }
    }
    assert (($result | columns | sort) == ($RESULT_NONE | columns | sort)) $"module-run: ($m.id) answered ($result | columns | str join ' ')"
    assert ($result.ok == ($result.error == null)) $"module-run: ($m.id) is ok: ($result.ok), with the error '($result.error)'"

    let notes = $result.log | lines | where ($it | str trim | str starts-with $NOTE_PREFIX)
        | each { str trim | str replace $NOTE_PREFIX "" | str trim }

    $notes | each { log-debug $"note: ($m.id): ($in)" {kind: note} } | ignore

    $result | insert id $m.id | insert notes $notes | insert ms (since-ms $start)
}

# A failed module's FAILURES line: its first failed declaration as <verb>/<kind> <target>, else <verb>/eval or run.
export def module-failure [result: record, verb: string, unevaluated: bool]: nothing -> string {
    # FAILURES is read back as <id> <verb>/<step>
    assert ($verb =~ '^[a-z-]+$') $"module-failure: ($result.id) failed in '($verb)', no verb"
    assert ($result.error != null) $"module-failure: ($result.id) did not fail"
    let failed = $result.outcomes | where not ok | get --optional 0
    let step = if $failed != null { $"($failed.kind) ($failed.target | str replace $nu.home-dir '~')" } else if $unevaluated { "eval" } else { "run" }
    let text = (if $failed != null { $failed.error } else { $result.error }) | default "failed"
    failure-line $result.id $"($verb)/($step)" $text
}

# Each module waiting on ids counts one predecessor fewer per id.
def waiting-release [waiting: record, dependents: record, ids: list<string>]: nothing -> record {
    assert equal $ids ($ids | uniq) "waiting-release: one module releases its dependents twice"
    let freed = $ids | each {|id| $dependents | get --optional $id | default [] | get id } | flatten
    if ($freed | is-empty) { return $waiting }
    let released = $freed | uniq --count | reduce --fold $waiting {|c, acc| $acc | update $c.value { $in - $c.count } }
    let early = $freed | uniq | where {|id| ($released | get $id) < 0 }
    assert ($early | is-empty) $"waiting-release: more predecessors done than there are: ($early | str join ' ')"
    $released
}

# Removes the marker dirs killed modules left behind, CANCEL_STALE after their last marker.
def killed-leftovers-remove []: nothing -> nothing {
    let tmp = $env.TMPDIR? | default /tmp
    let prefixes = [$CANCEL_PREFIX $BOUND_PREFIX $STREAM_PREFIX]
    # everything in $TMPDIR behind a prefix goes
    assert ($prefixes | all { $in =~ '^dot-[a-z]+' }) $"killed-leftovers-remove: not only dot's own: ($prefixes | str join ' ')"

    $prefixes | each {|prefix| glob ($tmp | path join $"($prefix)*") --no-symlink } | flatten | each {|left|
        # another run may remove it first; another user's is not ours to remove
        try { if (date now) - (ls --directory $left | get 0.modified) > $CANCEL_STALE { rm --recursive --force $left } }
    } | ignore
}

# Applies planned rows as parallel jobs; --timeout kills a module still running, which counts as failed.
export def pipeline-apply [ctx: record, planned: table, verb: string, jobs: int, args: list = [], --timeout: duration]: nothing -> table {
    assert ($verb != "") "pipeline-apply: no verb"
    assert ($jobs >= 1) $"pipeline-apply: ($jobs) jobs start nothing"
    assert ((is-admin) or ($env.DOT_LAYER? | default user) == $ctx.layer) $"pipeline-apply: writes the ($ctx.layer) layer's records elsewhere"
    # another run clears the marker of a module it takes for dead
    assert ($timeout == null or $timeout < $CANCEL_STALE) $"pipeline-apply: a module may run ($timeout), a marker lives ($CANCEL_STALE)"
    assert ($timeout == null or $timeout > 0sec) $"pipeline-apply: kills every module after ($timeout)"
    assert equal ($planned | get --optional id | uniq | length) ($planned | length) "pipeline-apply: a module planned twice"
    assert ($planned | all {|m| $m.id not-in $m.after }) "pipeline-apply: a module waits for itself"
    mut done = {}
    mut running = {}
    mut started = {}
    mut results = []
    # the modules that changed something this run: their dependents' plans predate it
    mut changed = []
    let planned_ids = $planned | each {|m| [$m.id true] } | into record
    let claims = $planned | each { $in.claims? } | compact
    mut pending = $planned | update after {|m| $m.after | where {|a| $planned_ids | get --optional $a | default false } | uniq }
    let dependents = $pending | each {|m| $m.after | each {|a| {after: $a, id: $m.id} } } | flatten | group-by after
    mut waiting = $pending | each {|m| [$m.id ($m.after | length)] } | into record
    # a timed-out module's marker: apply-module stops at its next action and the job sends nothing
    let cancel_dir = if $timeout == null { "" } else { killed-leftovers-remove; mktemp --directory --tmpdir $"($CANCEL_PREFIX)XXXXXX" }
    mut killed = false

    while ($pending | is-not-empty) or ($running | is-not-empty) {
        let finished = $done
        let busy = $running | columns | length
        let open = $waiting
        let ready = $pending | where {|m| ($open | get $m.id) == 0 }
        let held = $ready | each {|m| let why = module-held $m $finished; if $why != null { {id: $m.id, why: $why} } } | compact
        assert ($busy <= $jobs) $"pipeline-apply: ($busy) modules run at once, at most ($jobs)"

        if ($held | is-not-empty) {
            for h in $held {
                log-note $"($h.id): pending, ($h.why)" {module: $h.id}
                # a held module that did not evaluate either: its error is a failure too, not hidden behind the hold
                let error = $planned | where id == $h.id | get --optional 0.error
                let result = result-bare $h.id {ok: ($error == null), pending: $h.why, error: $error}

                $done = $done | insert $h.id (if $result.ok { "pending" } else { "failed" })
                $waiting = waiting-release $waiting $dependents [$h.id]
                $results = $results | append $result

                if not $result.ok {
                    if ($env.FAILURES_FILE? | is-not-empty) { fail (module-failure $result $verb true) {module: $h.id, verb: $verb} }
                    print $"--- ($h.id)\nerror: ($error)"
                }
            }

            $pending = $pending | where id not-in $held.id
            continue
        }

        let after_changed = $changed
        # its own meta.deps, not after: after holds whole groups and all of base, whose volatile steps change every run
        let ready = $ready | each {|m| if ($m.deps | any {|d| $d in $after_changed }) { $m | upsert replan true } else { $m } }
        # nothing to run (unchanged, or packages only): done here, a job each would cost more than all of them
        let instant = $ready | where {|m| (not $m.native or ($m.skipped and not ($m.replan? | default false))) and $m.error == null }

        if ($instant | is-not-empty) {
            $done = $done | merge ($instant | each {|m| [$m.id ok] } | into record)
            $waiting = waiting-release $waiting $dependents $instant.id
            $results = $results ++ ($instant | each {|m| result-bare $m.id })
            $pending = $pending | where id not-in $instant.id
            continue
        }

        let serial_wait = $ready | where serial | is-not-empty
        # a serial module rewrites a shared file (~/.claude.json) unlocked, so nothing else runs beside it
        let running_rows = $planned | where id in ($running | columns)
        let running_serial = $running_rows | any {|m| $m.serial? | default false }
        assert (not $running_serial or $busy == 1) $"pipeline-apply: a serial module runs beside others: ($running_rows.id | str join ' ')"
        # a lock (rustup's) admits one holder at a time beside everything else, where serial would idle the pool
        let held = $running_rows | each { $in.lock? } | compact
        assert equal $held ($held | uniq) $"pipeline-apply: a lock held twice: ($held | str join ' ')"
        let lockers = $ready | where {|m| not $m.serial and $m.lock? != null and $m.lock not-in $held } | uniq-by lock | get id
        let free = $ready | where {|m| not $m.serial and ($m.lock? == null or $m.id in $lockers) }
        let startable = if $running_serial { [] } else if $busy == 0 and $serial_wait { $ready | where serial | first 1 } else {
            $free | first ([($jobs - $busy) 0] | math max)
        }

        for m in $startable {
            let cancel = cancel-file $cancel_dir $m.id

            let id = job spawn {
                # a job that dies without sending would leave job recv waiting forever
                let result = try { with-env {DOT_CANCEL_FILE: $cancel} { module-run $ctx $m $verb $args $claims } } catch {|e|
                    result-bare $m.id {ok: false, error: (cause-text (cause-from-error $e))}
                }

                if $cancel == "" or not ($cancel | path exists) { $result | job send 0 }
            }

            $running = $running | insert $m.id $id
            $started = $started | upsert $m.id (date now)
            $pending = $pending | where id != $m.id
        }

        if ($running | is-empty) {
            error make {msg: $"nothing can start: ($pending.id | str join ' ') wait for each other"}
        }

        let result = if $timeout == null { job recv } else {
            let since = $started
            let late = $running | columns | where {|id| (date now) - ($since | get $id) > $timeout } | get --optional 0

            if $late != null {
                touch (cancel-file $cancel_dir $late)
                $killed = true
                try { job kill ($running | get $late) }
                # its processes carry DOT_RUN_FILE and DOTFILES_MODULE, setsid'd ones included
                procs-kill [$"DOTFILES_MODULE=($late)" $"DOT_RUN_FILE=($env.DOT_RUN_FILE? | default '')"]
                log-warn $"($late): ($verb) still running after ($timeout), killed" {module: $late}
                result-bare $late {ok: false, error: $"timed out after ($timeout)", ms: ($timeout / 1ms)}
            } else {
                # null once the longest running module reaches its timeout, killed on the next turn
                let deadline = ($since | select ...($running | columns) | values | math min) + $timeout
                try { job recv --timeout ([($deadline - (date now)) $RECV_WAIT_MIN] | math max) } catch { null }
            }
        }

        # a late send from a module already given up on, or from an earlier call's killed job
        if $result == null or $result.id not-in ($running | columns) { continue }
        $running = $running | reject $result.id
        let state = if not $result.ok { "failed" } else if $result.pending? != null { "pending" } else { "ok" }
        if $state == "pending" { log-note $"($result.id): pending, ($result.pending)" {module: $result.id} }
        $done = $done | insert $result.id $state
        # only an action that ran: a pending exec, a forget or a kept drift changed nothing a dependent reads
        let ran = $result.outcomes? | default [] | where {|o| $o.ok and $o.pending? == null and $o.kind not-in $UNCHANGED_KINDS }
        if ($ran | is-not-empty) { $changed = $changed | append $result.id }
        $waiting = waiting-release $waiting $dependents [$result.id]
        $results = $results | append $result

        if not $result.ok and ($env.FAILURES_FILE? | is-not-empty) {
            let unevaluated = ($planned | where id == $result.id | get --optional 0.error) != null
            fail (module-failure $result $verb $unevaluated) {module: $result.id, verb: $verb}
        }

        if ($result.log | str trim | is-not-empty) or not $result.ok {
            print $"--- ($result.id) \(($result.ms / 1000 | math round --precision 1)s\)"
            if ($result.log | str trim | is-not-empty) { print ($result.log | str trim --right) }
            if not $result.ok { print $"error: ($result.error)" }
        }
    }
    let answered = $results | get --optional id | sort
    assert equal $answered ($planned | get --optional id | sort) "pipeline-apply: not one result per planned module"
    assert (($done | columns | length) == ($planned | length)) $"pipeline-apply: ($done | columns | length) states for ($planned | length) modules"
    assert ($waiting | values | all { $in == 0 }) $"pipeline-apply: a predecessor nobody counted: ($waiting | to nuon)"

    # a killed job may still be between actions and must keep seeing its marker
    if $cancel_dir != "" and not $killed { rm --recursive --force $cancel_dir }

    $results
}

# The content of a barrier's watched paths: every file under each, unreadable ones by name only.
def watch-hash [paths: list<string>]: nothing -> string {
    # one that names nothing hashes the same forever, and its barrier would never run
    assert ($paths | all { $in starts-with "/" }) $"watch-hash: depends on the working directory: ($paths | str join ' ')"
    $paths | each {|p| if $p =~ $GLOB_META { glob $p } else if ($p | path exists) { [$p] } else { [] } } | flatten
    | each {|p| if ($p | path type) == dir { glob ($p | path join "**/*") --no-dir } else { [$p] } } | flatten | uniq | sort
    | each {|f| $"($f) (try { open --raw $f | hash sha256 } catch { "unreadable" })" } | str join "\n" | hash sha256
}

# Runs each barrier whose watched paths changed, last failed or force; the hash taken after it ignores its own writes.
export def barriers-run [ctx: record, force: bool]: nothing -> list<record> {
    $ctx.modules | where {|m| $m.cfg.enable and not $m.broken and $m.meta.barrier? != null } | each {|m|
        assert ($m.meta.barrier.run? | is-not-empty) $"barriers-run: the barrier of ($m.id) runs nothing"
        let file = state-path $m.id barrier
        let last = try { open $file } catch { null }
        let watch = $m.meta.barrier.watch? | default []
        assert ($watch | is-not-empty) $"barriers-run: the barrier of ($m.id) watches nothing"
        let dirty = $force or $last == null or not $last.ok or $last.hash != (watch-hash $watch)

        if not $dirty { return {id: $m.id, ran: false, ok: true, error: null} }
        let decl = {kind: step, target: $m.meta.barrier.run, argv: [], timeout: null, requires: null, network: false, then: []}
        let action = {module: $m.id, kind: step, target: $m.meta.barrier.run, reason: "barrier", decl: $decl, before: null, after: null}
        let outcome = with-env (platform-env $ctx.platform) { apply-module [$action] $m.dir $ctx.layer } | first
        let ok = $outcome.ok and $outcome.pending == null

        dir-create ($file | path dirname)

        {
            hash: (watch-hash $watch), ok: $ok, run: ($env.DOT_RUN_ID? | default "")
            built: (if $ok { date now | format date "%+" } else { $last.built? })
        } | to nuon | save-atomic $file

        let error = $outcome.error | default $outcome.pending
        assert ($ok == ($error == null)) $"barriers-run: ($m.id) is ok: ($ok), with the error '($error)'"
        {id: $m.id, ran: true, ok: $ok, error: $error}
    }
}
