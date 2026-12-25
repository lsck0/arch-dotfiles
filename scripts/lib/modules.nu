# Module discovery, ordering and evaluation, each batch in parallel child nus.
use options.nu [options-files options-read]

use log.nu *
use state.nu [dir-create LIB_DIR nu-bin SYSTEM_STATE xdg save-atomic bound-env]
use usage.nu [die]
use platform.nu [platform-env]
use profile.nu [profile-owner profile-names profile-file]

const SELF = path self
const REPO = path self ../..

# the verbs the engine calls on a module, and the hooks it reads while loading; nothing else is dispatched by name
export const VERBS = [link system theme apply backup restore update]
export const HOOKS = [detect packages]
const MARKER = "mod.nu"
const DEPENDENCIES = "dependencies.txt"
# a use or source of a .nu path, as a regex (the path in p) and as grep -E reads it; import-resolve finds the file
const IMPORT_LINE = '\s*(?:export\s+)?(?:use|source|source-env)\s+(?<p>[\w.]\S*\.nu)(?:\s|$)'
const IMPORT_GREP = '^\s*(export\s+)?(use|source|source-env)\s+[[:alnum:]_.][^[:space:]]*\.nu([[:space:]]|$)'
# owner only: the cache names the private secrets group's modules and their options
const DISCOVER_MODE = "600"
const DISCOVER_PREFIX = "discover"
# msgpackz parses in about 1 ms where nuon took 16 for every command's discover
const DISCOVER_EXT = "msgpackz"
const DISCOVER_ID_LENGTH = 16
export const ROOT_MODULES = [scripts]
export const SECRETS_GROUP = "secrets"
export const SECRETS_DATA = ["secrets/keys/**" "secrets/state/**"]
# owner_packages: installed only where an owner logs in (profile-owner), for the owner's lab or the [lsck0] mirror
const META_DEFAULT = {
    deps: [], packages: {pacman: [], native: [], flatpak: {}, nix: []}, owner_packages: {pacman: [], native: []}
    serial: false, lock: null
}
# the lib files modules-eval's child loads beside the module dirs; keep in step with its script
export const EVAL_LIB = [module.nu cause.nu]
# a verb or hook evaluated in a child nu is killed past this; a whole layer's batch takes seconds
const EVAL_TIMEOUT = 2min
const EVAL_TIMEOUT_ENV = "DOT_EVAL_TIMEOUT"
# a child nu's parse grows faster than its module count (151 link modules: 7 s in one, 0.5 s in 16), its spawn costs
# 40 ms: at least EVAL_CHILD_MODULES_MIN modules a child (detect's 13 probes in 4), at most EVAL_CHILDREN_MAX children
const EVAL_CHILD_MODULES_MIN = 3
const EVAL_CHILDREN_MAX = 16
# the verbs that do their work while evaluated (update, backup, restore) instead of declaring it
export const VERB_WORK_TIMEOUT = 30min
# a config home no login has: profile-load under it reads no profile and no options but PROFILE_FILE's
const PROFILE_HOME_NONE = "/nonexistent"

# The second word of a dependencies.txt line whose group is reached but not waited on; modules use meta.deps.
export const DEPENDENCY_UNORDERED = "unordered"

# The words of each non-comment line of a dependencies.txt, none for a missing file.
export def dependency-lines [file: path]: nothing -> list<list<string>> {
    if not ($file | path exists) { return [] }
    open --raw $file | lines | each { split row "#" | first | str trim | split row " " | where $it != "" } | where { is-not-empty }
}

# The names a dependencies.txt lists; --ordered: only those waited on, without the unordered ones.
export def names-read [file: path, --ordered]: nothing -> list<string> {
    dependency-lines $file | where {|words| not $ordered or ($words | get --optional 1) != $DEPENDENCY_UNORDERED } | each { first }
}

# The mod.nu and dependencies.txt files under configs/, absolute: git's lists skip ignored trees, else a walk.
def modules-markers [repo: path]: nothing -> list<string> {
    let configs = $repo | path join configs
    let dirs = [$repo ($configs | path join $SECRETS_GROUP)] | where ($it | path exists)

    let listed = $dirs | each {|d|
        if not ($d | path join .git | path exists) { return null }
        let within = if $d == $repo { "configs/" } else { "" }
        let globs = [$MARKER $DEPENDENCIES] | each { $":\(glob\)($within)**/($in)" }
        let found = ^git -C $d ls-files -z --cached --others --exclude-standard --deduplicate -- ...$globs | complete

        if $found.exit_code != 0 { return null }

        $found.stdout | split row (char nul) | where $it != "" | each {|f| $d | path join $f }
    }

    # each drops a null: a dir without its list is one row short
    if ($listed | length) != ($dirs | length) {
        return (glob $"($configs)/**/{($MARKER),($DEPENDENCIES)}" --no-dir --exclude $SECRETS_DATA)
    }

    let data = $SECRETS_DATA | each { str replace "/**" "/" | $"($configs)/($in)" }

    $listed | flatten | where {|f| ($f | path exists) and not ($data | any {|p| $f | str starts-with $p }) } | uniq
}

def native-script [mods: list<record>, body: string]: nothing -> string {
    let uses = $mods | enumerate | each {|m|
        $"module m($m.index) { export use ($m.item.dir | to nuon) *; export const DOT_MODULE = true }\nuse m($m.index)"
    }

    $uses | append $body | str join "\n"
}

# A child's log lines are in the run log already; other stderr (a deprecation, print -e) becomes a warning.
def child-warnings [stderr: string]: nothing -> nothing {
    let tag = $"($env.LOG_TAG? | default dotfiles): "
    let lines = $stderr | lines | where ($it | str trim) != ""

    $lines | where ($it | str starts-with $tag) | each { print -e $in } | ignore
    let other = $lines | where not ($it | str starts-with $tag)
    if ($other | is-not-empty) { log-warn ($other | str join "\n") }
}

# The shares of rows the parallel children parse, round robin so the heavy parses (obs, plasma, hyprland) spread.
def child-shares [rows: list]: nothing -> list<list> {
    let wanted = ($rows | length) // $EVAL_CHILD_MODULES_MIN
    let children = [([$wanted $EVAL_CHILDREN_MAX] | math min) 1] | math max
    $rows | enumerate | group-by --to-table {|e| $e.index mod $children } | each { $in.items.item }
}

# Each module dir's consts and exported commands; a mod.nu that does not parse is logged and marked broken.
def native-read [dirs: list<path>]: nothing -> list<record> {
    child-shares $dirs | par-each {|share| native-read-child $share } | flatten
}

# native-read's one child nu for dirs.
def native-read-child [dirs: list<path>]: nothing -> list<record> {
    let mods = $dirs | each {|dir| {dir: $dir} }

    let reads = $mods | enumerate | each {|m|
        $"{dir: ($m.item.dir | to nuon), consts: \($m($m.index) | reject DOT_MODULE\), commands: \(scope modules | where name == m($m.index) | get 0.commands.name\)}"
    }

    let script = native-script $mods $"[($reads | str join ' ')] | to nuon | save --force $env.DOT_EVAL_OUT"
    let out_file = mktemp --tmpdir
    let found = with-env {DOT_EVAL_OUT: $out_file} { ^(nu-bin) --no-config-file -I $LIB_DIR -c $script | complete }

    child-warnings $found.stderr
    let read = if $found.exit_code == 0 { open --raw $out_file | from nuon } else { null }
    rm --force $out_file
    if $read != null { return $read }

    let broken = $dirs | par-each --keep-order {|dir|
        {dir: $dir, check: (^(nu-bin) --no-config-file -I $LIB_DIR -c $"use ($dir | to nuon)" | complete)}
    }
        | where check.exit_code != 0

    if ($broken | is-empty) { error make {msg: $"reading the modules failed: ($found.stderr)"} }

    $broken | each {|b|
        log-debug ($b.check.stderr | str trim)
        log-err $"($b.dir | path relative-to $REPO)/mod.nu does not parse, left out: (error-brief $b.check.stderr --root $REPO)"
    } | ignore

    let rest = $dirs | where $it not-in $broken.dir
    (if ($rest | is-empty) { [] } else { native-read-child $rest }) ++ ($broken | each {|b| {dir: $b.dir, consts: {}, commands: [], broken: true} })
}

def modules-scan [repo: path, markers: list<path>]: nothing -> table {
    let natives = native-read ($markers | path dirname)

    $markers | path dirname | uniq | sort | each {|dir|
        let rel = $dir | path relative-to $repo
        let root = not ($rel | str starts-with "configs/")
        let id = if $root { $rel } else { $rel | path relative-to configs }
        let group = if $root { "" } else { $id | path split | first }
        let native = $natives | where dir == $dir | get --optional 0 | default {consts: {}, commands: []}
        let meta = $META_DEFAULT | merge deep --strategy=append ($native.consts.meta? | default {})
        let sibling_deps = if $root { [] } else { names-read ($dir | path join $DEPENDENCIES) --ordered | each {|d| $"($group)/($d)" } }

        {
            id: $id
            group: $group
            dir: $dir
            native: ($native.commands | where $it in ($VERBS ++ $HOOKS))
            verbs: ($native.commands | where $it in $VERBS)
            meta: ($meta | update deps { append $sibling_deps | uniq })
            options: ($native.consts.options? | default {})
            broken: ($native.broken? | default false)
        }
    }
}

# The file an import in file names, absolute, as nu finds it: next to file (always for ./ and ../), else in lib.
def import-resolve [file: string, import: string, lib: path]: nothing -> string {
    let near = $file | path dirname | path join $import | path expand
    if ($near | path exists) or ($import | str starts-with ".") { $near } else { $lib | path join $import | path expand }
}

# The imports of the .nu files at paths, one grep for all: file -> imported absolute .nu paths, missing ones too.
export def imports-map [paths: list<string>, lib: path = $LIB_DIR]: nothing -> record {
    if ($paths | is-empty) { return {} }
    let found = ^grep -rHE --include=*.nu $IMPORT_GREP ...$paths | complete
    # 1 is no match; 2 an unreadable path, whose imports then go uncounted
    if $found.exit_code > 1 { log-warn $"reading the imports failed: ($found.stderr | str trim)" }

    $found.stdout | lines | uniq
    | parse --regex $"^\(?<file>[^:]+\):($IMPORT_LINE)"
    | each {|r| {file: $r.file, import: (import-resolve $r.file $r.p $lib)} }
    | group-by file | items {|file, rows| [$file ($rows.import | uniq)] } | into record
}

# The .nu files the given files import, transitively: their consts feed the cached options and meta.
export def imports-walk [files: list<string>]: nothing -> list<string> {
    mut seen = $files
    mut todo = $files

    while ($todo | is-not-empty) {
        let known = $seen
        let found = imports-map $todo | values | flatten | uniq | where {|f| $f not-in $known and ($f | path exists) }
        $seen = $seen ++ $found
        $todo = $found
    }

    $seen | skip ($files | length)
}

# One cache per checkout, so worktree switches do not rescan; the caller's own, never root's.
def discover-cache [repo: path]: nothing -> path {
    let dir = if (is-admin) { $SYSTEM_STATE } else { xdg cache dotfiles }
    let id = $repo | path expand | hash sha256 | str substring 0..<$DISCOVER_ID_LENGTH
    $dir | path join $"($DISCOVER_PREFIX)-($id).($DISCOVER_EXT)"
}

# Removes the caches whose checkout is gone or whose repo is unreadable (a cut-off write); only a miss pays this.
# Another run's save-atomic temp (<cache>.<pid>-<x>.new) does not match the glob.
def discover-caches-prune [dir: path]: nothing -> nothing {
    for cache in (glob ($dir | path join $"($DISCOVER_PREFIX)*.($DISCOVER_EXT)")) {
        let repo = try { open $cache | get repo } catch { null }
        if $repo == null or not ($repo | path exists) { rm --force $cache }
    }
}

# The stat of every input, in one process (nu's ls took 40 ms for the repo's 290): a missing one changes it too.
def inputs-key [inputs: list<string>]: nothing -> string {
    let stat = ^stat --format "%n %s %.9Y" ...$inputs | complete
    [$stat.stdout $stat.stderr] | str join | hash sha256
}

# Every module in the repo, cached on the stat of the markers and their imports; selected: this platform runs it.
# The imports walked on the last miss are the cache's own: an edit that adds or drops one changes a stat'ed file first.
export def modules-discover [repo: path, groups: list<string>]: nothing -> table {
    let configs = $repo | path join configs
    let found = modules-markers $repo

    let markers = $found | where ($it | path basename) == $MARKER and ($it | path dirname) != $configs
        | append ($ROOT_MODULES | each {|r| $repo | path join $r $MARKER } | where ($it | path exists))

    let fixed = $markers | append ($found | where ($it | path basename) == $DEPENDENCIES) | append $SELF
    let cache = discover-cache $repo
    # an unreadable or empty cache (a cut-off write) is a miss, rescanned and written anew
    let cached = try { let c = open $cache; {key: $c.key, imports: $c.imports, modules: $c.modules} } catch { {key: ""} }
    let hit = $cached.key != "" and (inputs-key ($fixed ++ $cached.imports)) == $cached.key

    let found = if $hit { $cached.modules } else {
        let imports = imports-walk $markers
        let key = inputs-key ($fixed ++ $imports)
        let scanned = modules-scan $repo $markers

        if not ($scanned | any { $in.broken }) {
            dir-create ($cache | path dirname)
            discover-caches-prune ($cache | path dirname)
            {key: $key, imports: $imports, repo: ($repo | path expand), modules: $scanned} | to msgpackz
            | save-atomic $cache --mode $DISCOVER_MODE
        }

        $scanned
    }

    $found | insert selected {|m| $m.group in ["" $SECRETS_GROUP] or $m.group in $groups or $m.id in $groups }
}

# Exits 2 on an id that is no module. Called before a run is opened, so a typo is misuse and never the last run.
export def modules-known [repo: path, ids: list<string>]: nothing -> nothing {
    if ($ids | is-empty) { return }
    let known = modules-discover $repo [] | get id
    let unknown = $ids | where $it not-in $known
    if ($unknown | is-empty) { return }
    # a bare module name is the natural guess at a group/module id: offer the one id it ends
    let near = $unknown | each {|id| $known | where ($it | str ends-with $"/($id)") | if ($in | length) == 1 { $in.0 } } | compact
    let maybe = if ($near | is-empty) { "" } else { $", maybe ($near | str join ', ')" }
    die --misuse $"no module ($unknown | str join ', ')($maybe); dot plan --modules lists them"
}

# The modules root runs a hook of: system verb or packages hook, or a detect read by a root-run module's deps.
export def modules-root-run [modules: table]: nothing -> list<string> {
    let running = $modules | where {|m| $m.broken or "system" in $m.native or "packages" in $m.native }
    let read = $running | each {|m| $m.meta.deps ++ ($m.meta.reads? | default []) } | flatten | uniq
    let detecting = $modules | where {|m| "detect" in $m.native and $m.id in $read } | get id
    $running.id ++ $detecting | uniq
}

# The modules in run order, with after and level; ties by sorted id; Kahn sort over group edges plus meta.deps.
export def modules-graph [repo: path, modules: table]: nothing -> table {
    let ids = $modules.id
    let groups = $modules.group | uniq | where $it != ""
    let group_id_map = $modules | where group != "" | group-by group | items {|g, ms| [$g $ms.id] } | into record
    let grouped = $modules | where group != "" | get id
    let root_members = $modules | where group == "" | get id

    let group_info = $groups | each {|g|
        let dep_names = (if $g == $SECRETS_GROUP { $groups | where $it != $g } else {
            names-read ($repo | path join configs $g $DEPENDENCIES) --ordered | append (if $g == "base" { [] } else { [base] })
        } | uniq | where $it in $groups)

        {group: $g, dep_groups: $dep_names, after: ($dep_names | each {|d| $group_id_map | get $d } | flatten | uniq)
            total: ($group_id_map | get $g | length)}
    } | append {group: "", dep_groups: $groups, after: $grouped, total: ($root_members | length)}

    let group_total = $group_info | each {|g| [$g.group $g.total] } | into record

    # reverse edges at group granularity: which groups wait on group g
    let group_dependents = $group_info
        | each {|g| [$g.group ($group_info | where ($g.group in $it.dep_groups) | get group)] } | into record

    let with_after = $modules | join ($group_info | select group after dep_groups) group

    # meta.deps touch only the handful of modules declaring them; everyone else keeps the group-level after as is
    let plain_rows = $with_after | where ($it.meta.deps | is-empty) | insert meta_extra []

    let meta_rows = $with_after | where ($it.meta.deps | is-not-empty) | each {|m|
        let extra = $m.meta.deps | where {|a| $a != $m.id and $a in $ids } | uniq
        $m | update after ($m.after | append $extra | uniq) | insert meta_extra $extra
    }

    let sorted = ($plain_rows | append $meta_rows) | sort-by id
    let position = $sorted | enumerate | each {|r| [$r.item.id $r.index] } | into record

    let meta_dependents = $meta_rows
        | each {|m| $m.meta_extra | each {|d| {after: $d, id: $m.id} } } | flatten | group-by after

    let groups_waiting = $group_info | each {|g| [$g.group ($g.dep_groups | length)] } | into record
    mut group_done = $group_info | each {|g| [$g.group 0] } | into record
    mut group_max_level = {}
    mut pending_groups = $groups_waiting
    mut pending_meta = $sorted | each {|r| [$r.id ($r.meta_extra | length)] } | into record
    mut ready = $sorted | where {|r| ($groups_waiting | get $r.group) == 0 and ($r.meta_extra | is-empty) } | get id | sort

    mut done = {}
    mut order = []

    while ($ready | is-not-empty) {
        let id = $ready | first
        $ready = $ready | skip 1
        let next = $sorted | get ($position | get $id)
        let group_levels = $group_max_level
        let levels = $done

        let level = 1 + ([-1] ++ ($next.dep_groups | each {|g| $group_levels | get --optional $g | default (-1) })
            ++ ($next.meta_extra | each {|d| $levels | get --optional $d | default (-1) }) | math max)

        $done = $done | insert $id $level
        $order = $order | append ($next | reject dep_groups meta_extra | insert level $level)

        mut freed = []
        let g = $next.group
        let prior_max = $group_max_level | get --optional $g | default (-1)

        if $prior_max < $level { $group_max_level = $group_max_level | upsert $g $level }
        let gdone = ($group_done | get $g) + 1
        $group_done = $group_done | upsert $g $gdone

        if $gdone == ($group_total | get $g) {
            for dep in ($group_dependents | get --optional $g | default []) {
                let p = ($pending_groups | get $dep) - 1
                $pending_groups = $pending_groups | upsert $dep $p

                if $p == 0 {
                    let members = if $dep == "" { $root_members } else { $group_id_map | get $dep }
                    for mid in $members {
                        if ($pending_meta | get $mid) == 0 { $freed = $freed | append $mid }
                    }
                }
            }
        }

        for dependent in ($meta_dependents | get --optional $id | default [] | get --optional id | default []) {
            let p = ($pending_meta | get $dependent) - 1
            $pending_meta = $pending_meta | upsert $dependent $p

            if $p == 0 {
                let dg = ($sorted | get ($position | get $dependent)).group
                if ($pending_groups | get $dg) == 0 { $freed = $freed | append $dependent }
            }
        }

        if ($freed | is-not-empty) { $ready = $ready | append $freed | sort }
    }

    if ($order | length) != ($sorted | length) {
        let finished = $done
        error make {msg: $"dependency cycle among ($sorted | where id not-in ($finished | columns) | get id | str join ' ')"}
    }

    $order
}

# Evaluates verb per module in parallel children, in the modules' order; a child past --timeout reruns its modules one
# by one; --private: umask 077 for secrets.
export def modules-eval [modules: table, verb: string, cfgs: record, args: list, --private, --timeout: duration]: nothing -> table {
    if ($modules | is-empty) { return [] }

    # meta.native_only: the verbs a module declares nothing from on WSL, never evaluated there
    if $env.FORM_FACTOR? == "wsl" and ($modules | any {|m| $verb in ($m.meta?.native_only? | default []) }) {
        let evaluable = $modules | where {|m| $verb not-in ($m.meta?.native_only? | default []) }
        let evaluated = modules-eval $evaluable $verb $cfgs $args --private=$private --timeout=$timeout
        let by_id = $evaluated | each {|r| [$r.id $r] } | into record
        return ($modules | each {|m| $by_id | get --optional $m.id | default {id: $m.id, ok: true, decls: [], error: null} })
    }

    let timeout = $timeout | default (bound-env $EVAL_TIMEOUT_ENV $EVAL_TIMEOUT)
    let by_id = child-shares $modules | par-each {|share| modules-eval-child $share $verb $cfgs $args $timeout --private=$private } | flatten
        | each {|r| [$r.id $r] } | into record

    $modules | each {|m| $by_id | get $m.id }
}

# modules-eval's one child nu for modules.
def modules-eval-child [modules: table, verb: string, cfgs: record, args: list, timeout: duration, --private]: nothing -> table {
    let calls = $modules | enumerate | each {|m|
        let cfg = $cfgs | get $m.item.id | to nuon
        $"{id: ($m.item.id | to nuon), run: {|| cd ($m.item.dir | to nuon); with-env {DOTFILES_MODULE: ($m.item.id | to nuon)} { m($m.index) ($verb) ($cfg) ($args | each { to nuon } | str join ' ') } }}"
    }

    let body = $"[($calls | str join ' ')] | par-each --keep-order {|c| try { {id: $c.id, ok: true, decls: \(do $c.run | decls-flatten\), error: null} } catch {|e| {id: $c.id, ok: false, decls: [], error: \(cause-text \(cause-from-error $e\)\)} } } | to nuon | save --force $env.DOT_EVAL_OUT"
    let script = native-script ($modules | select dir) $"use module.nu *\nuse cause.nu [cause-from-error cause-text]\n($body)"
    let run = [(nu-bin) --no-config-file -I $LIB_DIR -c $script]
    let out_file = mktemp --tmpdir

    let bounded_run = bounded $timeout {
        with-env {DOT_EVAL_OUT: $out_file} {
            if $private { ^bash -c 'umask 077 && exec "$@"' private ...$run | complete } else { ^($run | first) ...($run | skip 1) | complete }
        }
    }

    if $bounded_run.timed_out {
        rm --force $out_file

        if ($modules | length) == 1 {
            log-warn $"($modules.0.id): evaluating ($verb) still running after ($timeout), killed"
            return [{id: $modules.0.id, ok: false, decls: [], error: $"evaluating ($verb) timed out after ($timeout)"}]
        }

        log-warn $"evaluating ($verb) of ($modules | length) modules still running after ($timeout), killed: evaluating each alone"
        return ($modules | each {|m| modules-eval-child [$m] $verb $cfgs $args $timeout --private=$private } | flatten)
    }

    let out = $bounded_run.value
    child-warnings $out.stderr
    let result = if $out.exit_code == 0 and ($out_file | path type) == "file" { open --raw $out_file | from nuon } else { null }
    rm --force $out_file

    if $result == null {
        error make {msg: $"evaluating ($verb) exited ($out.exit_code): ($out.stdout)($out.stderr)"}
    }

    $result
}

# Each module's packages, its hook and (where an owner logs in) owner_packages merged, native ones dropped on WSL; ok
# false: the hook failed, meta alone.
export def modules-packages-each [modules: table, platform: record]: nothing -> table {
    let wsl = $platform.form_factor == "wsl"
    let computing = $modules | where {|m| "packages" in $m.native }

    # a hook reads the platform's facts (OFFLOAD, FORM_FACTOR) from env, whoever calls it
    let results = with-env (if "facts" in $platform { platform-env $platform } else { {} }) {
        modules-eval $computing packages ($computing | each {|m| [$m.id $m.cfg] } | into record) []
    }

    $results | where not ok | each { log-warn $"($in.id): packages failed, checking its meta alone: ($in.error)" } | ignore
    let computed = $results | each {|r| [$r.id {ok: $r.ok, decls: ($r.decls | get --optional 0 | default {})}] } | into record
    let owner = profile-owner

    $modules | each {|m|
        let hook = $computed | get --optional $m.id | default {ok: true, decls: {}}
        let owned = if $owner { $m.meta.owner_packages? | default {} } else { {} }
        let p = $m.meta.packages | merge deep --strategy=append $hook.decls | merge deep --strategy=append $owned
        let pacman = $p.pacman ++ (if $wsl { [] } else { $p.native }) ++ (package-managers $p)
        {id: $m.id, pacman: $pacman, flatpak: $p.flatpak, nix: $p.nix, ok: $hook.ok}
    }
}

# The pacman packages of the managers that install a module's flatpak and nix apps, so they come with the first app.
def package-managers [p: record]: nothing -> list<string> {
    [[name wanted]; [flatpak ($p.flatpak | is-not-empty)] [nix ($p.nix | is-not-empty)]] | where wanted | get name
}

# The pacman, flatpak and nix packages every enabled module on this platform declares.
export def modules-packages [modules: table, platform: record]: nothing -> record {
    let declared = modules-packages-each ($modules | where {|m| $m.selected and $m.cfg.enable }) $platform
    # a broken module or a failed packages hook declares too little: callers must not remove by this list
    let incomplete = ($declared | where not ok | get id) ++ ($modules | where {|m| $m.selected and ($m.broken? | default false) } | get id)

    {
        pacman: ($declared | each { $in.pacman } | flatten | append $platform.extra_packages | uniq | sort)
        flatpak: ($declared | reduce --fold {} {|p, acc| $acc | merge $p.flatpak })
        nix: ($declared | each { $in.nix } | flatten | uniq | sort)
        incomplete: $incomplete
    }
}

# The envs a packages hook is evaluated under to learn every package: each profile and none, each option value.
export def packages-every-context [repo: path]: nothing -> record {
    let profiles = profile-names $repo | each { profile-file $repo $in } | append ""
        | each {|f| {PROFILE_FILE: $f, XDG_CONFIG_HOME: $PROFILE_HOME_NONE} }

    let options_files = options-files ($repo | path join platforms) | append (options-files ($repo | path join profiles))

    let values = $options_files | sort | each {|f|
        options-read $f | items {|id, opts| $opts | items {|name, value| {id: $id, name: $name, value: $value} } } | flatten
    } | flatten

    {profiles: $profiles, values: $values}
}

# Every package a module can declare: meta, flatpak and nix managers, and its hook under every profile and option.
export def module-packages-every [m: record, every: record]: nothing -> list<string> {
    let owner = $m.meta.owner_packages? | default {} | values | flatten
    let own = $m.meta.packages.pacman ++ $m.meta.packages.native ++ (package-managers $m.meta.packages) ++ $owner
    if "packages" not-in $m.native { return $own }
    let defaults = $m.cfg | upsert enable true | merge ($m.options | items {|name, spec| [$name $spec.default] } | into record)

    let variants = $m.options | items {|name, spec|
        let set = $every.values | where id == $m.id and name == $name | get value
        let type = $spec.type | str trim --right --char "?"
        let nullable = if $type != $spec.type { [null] } else { [] }
        # a list option's choices are entries, no values of it
        let choices = if ($type | str starts-with "list<") { null } else { $spec.choices? }
        let values = $choices | default (if $type == bool { [true false] } else { [] }) | append $nullable | append $set | uniq

        $values | each {|v| $defaults | upsert $name $v }
    } | flatten | prepend $defaults | uniq

    let runs = $every.profiles | each {|p| $variants | each {|cfg| {env: $p, cfg: $cfg} } } | flatten

    let hooked = $runs | par-each {|r|
        with-env $r.env { modules-eval [$m] packages {$m.id: $r.cfg} [] } | get 0.decls | get --optional 0 | default {}
        | select --optional pacman native | values | flatten | compact
    } | flatten

    $own ++ ($hooked | sort) | compact | uniq
}
