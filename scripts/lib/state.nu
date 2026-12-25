# Where dot keeps its state and the primitives every writer uses: the lock, the atomic save, path-kind.

use std/assert
use proc.nu [succeeds]

export const SYSTEM_REPO = "/var/lib/dotfiles/repo"
export const SYSTEM_STATE = "/var/lib/dotfiles"
export const SYSTEM_CACHE = "/var/cache/dotfiles"
export const LIB_DIR = path self .
# root runs nu only by absolute path, never what a user's PATH resolves
export const NU_ROOT = "/usr/bin/nu"
# the install subprocess exit code for a user-aborted install; shared across the stage, run and system-apply boundaries
export const EXIT_ABORTED = 2
# a run that left work pending (a system part skipped, a module waiting on its packages); nothing failed
export const EXIT_PENDING = 3
# root's install writes it once its pacman pass went through; the install stage clears it first and reads it after
export const INSTALL_PASS_FILE = $SYSTEM_STATE | path join install-pass
# the login banner of an install chain whose config stage failed; the next clean full dot apply removes it
export const CONFIG_ISSUE = "/etc/issue.d/dotfiles-config.issue"
# the login banner of an install chain left waiting on the network; the first run with none waiting removes it
export const PENDING_ISSUE = "/etc/issue.d/dotfiles-pending.issue"
# the login banner of a chain that reached config with secrets locked; base/yubikey removes it once they unlock
export const SECRETS_ISSUE = "/etc/issue.d/dotfiles-secrets.issue"
# the Description= of a user-hook's path and service unit before "<name> hook"; doctor finds hooks by them
export const HOOK_WATCH_PREFIX = "watch for the"
export const HOOK_RUN_PREFIX = "run the"
const LOCKED_SCRIPT = path self locked.nu
# membership in it makes a login an admin: sudo, pkexec and the system layer are its
export const ADMIN_GROUP = "wheel"
# useradd's skeleton for a new login: none of /etc/skel's bash files, core/zsh owns the shell setup
export const EMPTY_SKEL = "/var/empty"
# what pgrep -x compares a name with: the kernel keeps no more of a comm
const COMM_LENGTH_MAX = 15
const LOCKED_OPS = [json-update ini-update]
const MODE = '^[0-7]{3,4}$'
const WORLD_WRITABLE = '[2367]$'

# A path under an XDG base dir (config, data, cache, state, runtime), honoring XDG_*_HOME and XDG_RUNTIME_DIR.
export def xdg [kind: string, ...parts: string]: nothing -> path {
    # path join starts over at an absolute part, and the base dir would be gone
    assert ($parts | all {|p| not ($p | str starts-with "/") }) $"xdg ($kind): an absolute part in ($parts | to nuon)"
    assert (".." not-in ($parts | path split | flatten)) $"xdg ($kind): ($parts | to nuon) leaves the base dir"

    let base = match $kind {
        config => ($env.XDG_CONFIG_HOME? | default ($nu.home-dir | path join .config))
        data => ($env.XDG_DATA_HOME? | default ($nu.home-dir | path join .local share))
        cache => ($env.XDG_CACHE_HOME? | default ($nu.home-dir | path join .cache))
        state => ($env.XDG_STATE_HOME? | default ($nu.home-dir | path join .local state))
        runtime => ($env.XDG_RUNTIME_DIR? | default $"/run/user/(^id -u | str trim)")
        _ => (error make {msg: $"xdg: no base dir '($kind)'"})
    }

    $base | path join ...$parts
}

# The time dot records (run ids, module records, preserved stamps); DOT_NOW pins it, as sim.test.nu does.
export def clock-now []: nothing -> datetime {
    let pinned = $env.DOT_NOW? | default ""
    # into datetime also reads a bare number or a word, as a day nobody meant
    assert ($pinned == "" or $pinned =~ '^\d{4}-\d{2}-\d{2}') $"clock-now: DOT_NOW is no date: ($pinned)"
    if $pinned == "" { date now } else { $pinned | into datetime }
}

# A bound the env var name overrides with a duration (sim.test.nu's short ones), else fallback.
export def bound-env [name: string, fallback: duration]: nothing -> duration {
    assert ($name | str starts-with "DOT_") $"bound-env: ($name) is not one of dot's variables"
    assert ($fallback > 0sec) $"bound-env ($name): a bound of ($fallback) never lets anything run"
    let set = $env | get --optional $name | default ""
    let bound = if $set == "" { $fallback } else { $set | into duration }
    assert ($bound > 0sec) $"($name): a bound of ($bound) never lets anything run"
    $bound
}

# A KEY=value file as a record; one pair of surrounding quotes is dropped, a later key wins, a missing file is {}.
export def env-file-load [file: path]: nothing -> record {
    if not ($file | path exists) { return {} }
    let pairs = open --raw $file | lines | parse --regex '^(?<key>[A-Za-z_][A-Za-z0-9_]*)=(?<value>.*)$'
    let values = $pairs | reduce --fold {} {|e, acc| $acc | upsert $e.key ($e.value | str trim | str replace --regex '^"(.*)"$' '$1') }
    assert (($values | columns | length) == ($pairs | get key | uniq | length)) $"env-file-load: ($file) lost a key"
    $values
}

# A file's text, trimmed; fallback when it is missing or unreadable.
export def file-trim [file: path, fallback: any = ""]: nothing -> any {
    assert ($file != "") "file-trim: an empty path, the fallback would hide it"
    try { open --raw $file | str trim } catch { $fallback }
}

# A file's text as it is; fallback when it is missing or unreadable. What a config keeps while its secret is locked.
export def file-raw [file: path, fallback: any = ""]: nothing -> any {
    assert ($file != "") "file-raw: an empty path, the fallback would hide it"
    try { open --raw $file } catch { $fallback }
}

# A file's lines that are not blank, none when it is missing or unreadable.
export def file-lines [file: path]: nothing -> list<string> {
    assert ($file != "") "file-lines: an empty path, no lines would hide it"
    try { open --raw $file | lines | where ($it | str trim) != "" } catch { [] }
}

# The text with each @key@ replaced by its value.
export def text-render [values: record]: string -> string {
    let template = $in
    assert ($values | columns | all { $in =~ '^[\w-]+$' }) $"text-render: a key no @key@ can spell: ($values | columns | str join ' ')"
    assert (null not-in ($values | values)) $"text-render: a key without a value: ($values | columns | str join ' ')"
    $values | transpose key value
    | reduce --fold $template {|pair, text| $text | str replace --all $"@($pair.key)@" ($pair.value | into string) }
}

# A consistent copy of a live SQLite db; .backup into a fresh file, as into an old copy it bumps a counter every run.
export def sqlite-snapshot [db: path, copy: path]: nothing -> nothing {
    assert ($db != $copy) $"sqlite-snapshot: ($db) onto itself"
    # mv would put the snapshot inside a directory
    assert ((path-kind $copy) != dir) $"sqlite-snapshot: ($copy) is a directory"
    # .backup takes its file in single quotes
    assert not ($copy | str contains "'") $"sqlite-snapshot: a quote in ($copy)"
    let next = $"($copy).new"
    dir-create ($copy | path dirname)
    rm --force $next
    ^sqlite3 $db $".backup '($next)'"
    mv --force $next $copy
    assert ((path-kind $copy) == file) $"sqlite-snapshot: no copy at ($copy)"
}

# Whether a process of this exact name runs: a theme or reload step only acts on a running app.
export def process-running [name: string]: nothing -> bool {
    assert (($name | str length) in 1..$COMM_LENGTH_MAX) $"process-running: pgrep -x never matches '($name)', a comm has at most ($COMM_LENGTH_MAX)"
    assert not ($name | str contains "/") $"process-running: ($name) is a path, no comm"
    succeeds pgrep -x $name
}

export def group-exists [name: string]: nothing -> bool {
    # getent answers a number by gid
    assert ($name =~ '^[a-z_]') $"group-exists: '($name)' is no group name"
    succeeds getent group $name
}

# A switch as the argv it was given: [--name] when on.
export def flag [name: string, on: bool]: nothing -> list<string> {
    assert ($name =~ '^[a-z]') $"flag: '($name)' is spelled without its dashes"
    if $on { [$"--($name)"] } else { [] }
}

export def unit-active [unit: string, --user]: nothing -> bool {
    assert ($unit != "") "unit-active: no unit named"
    assert ($unit !~ '^-|\s') $"unit-active: '($unit)' is not one unit's name"
    succeeds systemctl ...(flag user $user) is-active --quiet $unit
}

# Whether the running layer is root's: root itself, or a user planning the system layer.
export def layer-system []: nothing -> bool {
    assert ($env.DOT_LAYER? in [null "" user system]) $"layer-system: DOT_LAYER is '($env.DOT_LAYER?)'"
    (is-admin) or ($env.DOT_LAYER? == "system")
}

# The running layer's state dir; the system layer's is root's even when a user plans it.
export def state-dir []: nothing -> path {
    if (layer-system) { $SYSTEM_STATE } else { xdg state dotfiles }
}

# A path under the running layer's cache dir, root's for the system layer as with state-dir.
export def cache-dir [...parts: string]: nothing -> path {
    assert ($parts | all {|p| not ($p | str starts-with "/") }) $"cache-dir: an absolute part in ($parts | to nuon)"
    assert (".." not-in ($parts | path split | flatten)) $"cache-dir: ($parts | to nuon) leaves the cache"
    if (layer-system) { $SYSTEM_CACHE } else { xdg cache dotfiles } | path join ...$parts
}

# Whether this login is in the admin group, so it may reach root.
export def admin []: nothing -> bool {
    let groups = ^id -nG | complete | get stdout | str trim
    assert ($groups != "") "admin: id named no group of this login"
    $ADMIN_GROUP in ($groups | split row " ")
}

export def nu-bin []: nothing -> string {
    if (is-admin) { $NU_ROOT } else { "nu" }
}

# Runs op of locked.nu under flock on lock: nu holds no fd lock, so the critical section is a process of its own.
export def state-locked [lock: path, op: string, args: record]: nothing -> any {
    assert ($lock | str starts-with "/") $"state-locked ($op): the lock ($lock) depends on the working directory"
    assert ($op in $LOCKED_OPS) $"state-locked: locked.nu has no ($op)"
    assert ($args.file? != null) $"state-locked ($op): no file to write"
    # the write renames over its file: a lock on it would guard an inode nobody opens again
    assert ($args.file != $lock) $"state-locked ($op): ($lock) is both the lock and the file"
    dir-create ($lock | path dirname)
    $args | to json --raw | ^flock $lock (nu-bin) --no-config-file --stdin -I $LIB_DIR $LOCKED_SCRIPT $op
}

# Saves through a temp and a rename, so no reader sees half a file; --mode is set before a byte is written.
export def save-atomic [file: path, --mode: string]: [string -> nothing, binary -> nothing] {
    let text = $in
    assert ($mode == null or $mode =~ $MODE) $"save-atomic ($file): mode ($mode) is not octal"
    assert ($mode == null or $mode !~ $WORLD_WRITABLE) $"save-atomic ($file): mode ($mode) lets everyone write it"
    let file = if (path-kind $file) == "symlink" { ^readlink -f $file | str trim } else { $file }
    assert ($file != "") "save-atomic: a link that resolves to nothing"
    # mv would put the temp file inside a directory and call it done
    if (path-kind $file) == dir { error make {msg: $"save-atomic: ($file) is a directory"} }
    let tmp = $"($file).($nu.pid)-(random chars --length 6).new"

    if $mode != null {
        "" | save --raw $tmp
        ^chmod $mode $tmp
    }

    $text | save --force --raw $tmp
    let size_wanted = if ($text | describe) == binary { $text | bytes length } else { $text | str length --utf-8-bytes }
    let size_written = ls --all $tmp | get 0.size | into int
    assert ($size_written == $size_wanted) $"save-atomic ($file): ($size_written) of ($size_wanted) bytes reached ($tmp)"
    # the old mode carries over, but never world-writable: a stray one would stick to every later write
    if $mode == null and ($file | path exists) { ^chmod --reference $file $tmp; ^chmod o-w $tmp }
    mv --force $tmp $file
    assert ((path-kind $tmp) == "") $"save-atomic: ($tmp) is still there after the rename"
    assert ((path-kind $file) == file) $"save-atomic: no file at ($file) after the rename"
}

# Runs body on a fresh dir under parent (default $TMPDIR), removed after it whether body fails or not.
export def tmp-dir-run [body: closure, --parent: path]: nothing -> any {
    let dir = if $parent == null { mktemp --directory } else { mktemp --directory --tmpdir-path $parent }
    # it is removed whole at the end
    assert ($dir | str starts-with "/") $"tmp-dir-run: ($dir) is not absolute"
    assert (ls --all $dir | is-empty) $"tmp-dir-run: ($dir) is not fresh"
    let result = try { do $body $dir } catch {|e| rm --recursive --force $dir; error make $e }
    rm --recursive --force $dir
    $result
}

# The regular files under dir, absolute; --every-kind: every entry but a directory, links and devices too.
export def files-under [dir: path, --every-kind]: nothing -> list<path> {
    assert ($dir =~ '^[^-]') $"files-under: find reads '($dir)' as an option"
    # find lists nothing under a link it is given by name
    assert ((path-kind $dir) != symlink) $"files-under: ($dir) is a link"
    let kind = if $every_kind { [! -type d] } else { [-type f] }
    let files = ^find $dir -mindepth 1 ...$kind -print0 | split row (char nul) | where $it != ""
    assert (($files | is-empty) or ($files | first | str starts-with $dir)) $"files-under: ($files | first 1) is not under ($dir)"
    $files
}

# mkdir -p for the engine, never nu's builtin: nu's mkdir and cp read the umask by setting it to 0 and back
# (uucore before 0.13), so two job threads racing there leave the process and every child it starts at umask 0.
export def dir-create [...dirs: path]: nothing -> nothing {
    assert ("" not-in $dirs) "dir-create: an empty path"
    assert ($dirs | all { $in =~ '^[/~]' }) $"dir-create: ($dirs | str join ' ') depends on the working directory"
    let missing = $dirs | where { (path-kind $in) != dir }
    if ($missing | is-not-empty) { ^mkdir -p -- ...$missing }
    assert ($missing | all { (path-kind $in) != "" }) $"dir-create: still missing after mkdir, of ($missing | str join ' ')"
}

# Puts next in dest's place by one renameat2 RENAME_EXCHANGE, never neither; both sit on one filesystem.
export def path-swap [next: path, dest: path]: nothing -> nothing {
    assert ($next != $dest) $"path-swap: ($next) with itself"
    assert (($next | path dirname) == ($dest | path dirname)) $"path-swap: ($next) and ($dest) in two directories, maybe two filesystems"
    assert ((path-kind $next) != "") $"path-swap: nothing at ($next) to put at ($dest)"
    if (path-kind $dest) == "" { mv $next $dest; return }
    ^mv --exchange --no-target-directory $next $dest
    rm --recursive --force $next
    assert ((path-kind $next) == "") $"path-swap: the old ($dest) is still at ($next)"
    assert ((path-kind $dest) != "") $"path-swap: ($dest) is gone"
}

# Copies next over the file dest and removes next, keeping dest's inode for watchers; dest ends in mode.
export def file-replace-in-place [next: path, dest: path, mode: string]: nothing -> nothing {
    assert ($next != $dest) $"file-replace-in-place: ($next) onto itself, then removed"
    assert ((path-kind $next) == file) $"file-replace-in-place: no file at ($next)"
    assert ($mode =~ $MODE) $"file-replace-in-place ($dest): mode ($mode) is not octal"
    assert ($mode !~ $WORLD_WRITABLE) $"file-replace-in-place ($dest): mode ($mode) lets everyone write it"
    # owner-writable and private before the content, the declared mode after: a read-only mode would refuse the cp
    ^chmod u+w,go-rwx $dest
    ^cp $next $dest
    ^chmod $mode $dest
    rm $next
    assert ((path-kind $dest) != "") $"file-replace-in-place: ($dest) is gone"
}

# The path type, "" for a missing path or one under a dir this process cannot read (path type fails there).
export def path-kind [path: path]: nothing -> string {
    try { $path | path type | default "" } catch { "" }
}

# Every module record under dir (the running layer's state by default), of verb, of ids and outside except when given:
# id, verb and the record, an unparseable one read as {outputs: []}; only those kept are opened.
export def module-records [dir?: path, --verb: string = "*", --ids: list<string>, --except: list<string> = []]: nothing -> table {
    assert ($verb != "") "module-records: an empty verb matches no record"
    assert not ($verb | str contains "/") $"module-records: ($verb) is a path, no verb"
    assert ($ids == null or ($ids | all {|i| $i !~ '^/|/$' })) $"module-records: a path among the ids: ($ids | to nuon)"
    let root = $dir | default (state-dir) | path join modules
    assert ($ids == null or ($ids | all {|i| $i not-in $except })) $"module-records: ($ids | to nuon) both asked for and left out"
    let records = glob ($root | path join "**" $"($verb).nuon") --no-dir
        | each {|f| {id: ($f | path dirname | path relative-to $root), verb: ($f | path parse | get stem), file: $f} }
        | where {|r| ($ids == null or $r.id in $ids) and $r.id not-in $except }
        | par-each --keep-order {|r| {id: $r.id, verb: $r.verb, record: (try { open $r.file } catch { {outputs: []} })} }
    $records
}

# Every output of the running layer's records, or of ids; an unparseable record counts as empty.
export def recorded-outputs [ids?: list<string>]: nothing -> list<record> {
    module-records --ids $ids | each { $in.record.outputs? | default [] } | flatten
}

# Newest write per path across all records, so one verb's merge onto another's file is no drift.
export def recorded-hashes []: nothing -> record {
    recorded-outputs | outputs-hashes
}

# recorded-hashes over outputs already read.
export def outputs-hashes []: list<record> -> record {
    let written = where {|o| $o.kind in [file json ini] and ($o.hash? | default null) != null }
    let hashes = $written | sort-by {|o| $o.at? | default 0 } | each {|o| [$o.target $o.hash] } | into record
    assert (($hashes | columns | length) == ($written | get target | uniq | length)) "outputs-hashes: a path without its hash"
    $hashes
}

export def command-exists [name: string]: nothing -> bool {
    assert ($name != "") "command-exists: no name"
    assert ($name !~ '\s') $"command-exists: '($name)' is a command line, no name"
    which $name | is-not-empty
}

export def home [...parts: string]: nothing -> path {
    assert ($parts | all {|p| not ($p | str starts-with "/") }) $"home: an absolute part in ($parts | to nuon)"
    assert (".." not-in ($parts | path split | flatten)) $"home: ($parts | to nuon) leaves the home"
    $nu.home-dir | path join ...$parts
}

# The system python's major.minor, as a venv over its site-packages is bound to it.
export def python-minor []: nothing -> string {
    let minor = ^/usr/bin/python3 -c "import sys; print(f'{sys.version_info[0]}.{sys.version_info[1]}')" | str trim
    assert ($minor =~ '^\d+\.\d+$') $"python-minor: python3 answered '($minor)'"
    $minor
}

# A structured file's contents, {} when it is missing or does not parse.
export def open-or-empty [file: path]: nothing -> any {
    assert ($file != "") "open-or-empty: an empty path, {} would hide it"
    try { open $file } catch { {} }
}
