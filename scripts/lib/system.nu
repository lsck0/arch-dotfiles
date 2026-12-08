# Root never runs user-writable files: the user packs repo and secrets, the root copy unpacks them.

use log.nu *
use state.nu [SYSTEM_REPO SYSTEM_STATE nu-bin tmp-dir-run xdg path-swap]
use secrets.nu [secret-is-plaintext]
use platform.nu [PLATFORM_REPO_LOCAL]
use modules.nu [modules-discover modules-root-run imports-map]
use proc.nu [succeeds]

const BOOTSTRAP = "bootstrap.sh"
const SYSTEM_PATHS = [$BOOTSTRAP configs migrations platforms profiles scripts]
export const FINGERPRINT_VALUE = '[0-9A-F]{40}'
export const ENTRY = "scripts/lib/system-apply.nu"
export const SECRETS_PREFIX = "configs/secrets/"
export const SECRETS_DIGEST = ".secrets-digest"
# root's record of the keys/ secrets its last config stage was handed, as secrets-digest: wheel reads it, nobody else
export const SYSTEM_SECRETS_DIGEST = $SYSTEM_STATE | path join secrets-digest
# what root's last `apply` ran for which run: {run, root_run, stages: [{stage, code, failures}]}
export const SYSTEM_STAGES = $SYSTEM_STATE | path join stages.nuon
export const RUN_ID = '^\d{8}T\d{6}-[a-z0-9]{4}$'
const PARSE_CHECK_LIMIT = 50
# in the signature of an `apply` that takes the asking run's id as its third positional, the current form
const ENTRY_RUN_POSITIONAL = "stage: string, run?: string"
# in the signature of an `apply` from before it, which takes the id as `--run <id>` and rejects a third positional
const ENTRY_RUN_FLAG = "--run: string"

# The value of a NAME=value line in bootstrap.sh, the one source of the url and signing key.
export def bootstrap-const [repo: path, name: string, value: string = '\S+']: nothing -> string {
    let found = open --raw ($repo | path join $BOOTSTRAP) | parse --regex ('(?m)^' + $name + '=(?<v>' + $value + ')$') | get v
    if ($found | length) != 1 { error make {msg: $"($BOOTSTRAP) has no single ($name)=($value)"} }
    $found.0
}

# The primary fingerprint the verify argv's gpg status lines report on a keyring of key alone, run as login as; "" when it fails.
export def signature-signer [key: path, verify: list<string>, --as: string]: nothing -> string {
    tmp-dir-run {|gnupg|
        if $as != null { ^chown $as $gnupg }
        let prefix = (if $as == null { [] } else { [runuser -u $as --] }) ++ [env $"GNUPGHOME=($gnupg)"]
        let status = try {
            run-external ...[...$prefix gpg --batch --quiet --import $key]
            run-external ...$prefix ...$verify | complete
        } catch {|e| {error: $e} }
        # the import started gpg-agent and scdaemon (which holds the card reader) with a socket dir under /run/user/<uid>/gnupg
        run-external ...[...$prefix gpgconf --kill all] | complete | ignore
        run-external ...[...$prefix gpgconf --remove-socketdir] | complete | ignore
        if ($status | get --optional error) != null { error make $status.error }
        if $status.exit_code != 0 { return "" }
        $"($status.stdout)\n($status.stderr)" | lines | parse --regex '^\[GNUPG:\] VALIDSIG .* (?<primary>[0-9A-F]{40})$' | get --optional 0.primary | default ""
    }
}

# What adduser verifies a new login's checkout with, read by root outside any module: bootstrap.sh and its key.
def trust-files [checkout: path]: nothing -> list<string> {
    if not ($checkout | path join $BOOTSTRAP | path exists) { return [] }
    [$BOOTSTRAP (bootstrap-const $checkout SIGNING_KEY_FILE)]
}

# The secrets group's module files (never keys/), which ride in the root copy like configs/.
def private-files [checkout: path, which: string]: nothing -> list<string> {
    let dir = $checkout | path join configs secrets
    if not ($dir | path join .git | path exists) { return [] }
    ^git -C $dir ls-files -z $which --exclude-standard --deduplicate | split row (char nul)
    | where {|f|
        let parts = $f | path split
        let module = $f != "" and ($parts | length) > 1 and $parts.0 != keys and ($dir | path join $parts.0 mod.nu | path exists)
        $module and ($dir | path join $f | path type) == "file" and (secret-is-plaintext ($dir | path join $f))
    }
    | each { $"($SECRETS_PREFIX)($in)" }
}

# One sha256 over the secrets group's files, which the root copy keeps root-only, so the user compares unread.
export def secrets-digest [dir: path, files: list<string>]: nothing -> string {
    $files | sort | each {|f| $"(open --raw ($dir | path join $f) | hash sha256)  ($f)" } | str join "\n" | hash sha256
}

# Each module dir under configs/ and whether root runs any of its hooks; the ids in also count as if it did.
def module-dirs-root [checkout: path, also: list<string> = []]: nothing -> record {
    let base = $checkout | path expand
    let modules = modules-discover $base [] | where group != ""
    let root = modules-root-run $modules | append $also
    $modules | each {|m| [($m.dir | path relative-to $base) ($m.id in $root)] } | into record
}

# The nearest module dir (module-dirs-root's key) f sits in, null outside every module under configs/.
def module-dir [f: string, modules: record]: nothing -> any {
    mut dir = $f | path dirname
    while $dir not-in ["" "."] {
        if ($modules | get --optional $dir) != null { return $dir }
        $dir = $dir | path dirname
    }
    null
}

# Whether root runs f: anything outside a module under configs/ (scripts/ whole), and every file of a root-run module.
def root-runs [f: string, modules: record]: nothing -> bool {
    let dir = module-dir $f $modules
    $dir == null or ($modules | get $dir)
}

# Whether root can read f: what it runs, and any .nu file (a root-run module may import it).
def root-reads [f: string, modules: record]: nothing -> bool {
    ($f | str ends-with ".nu") or (root-runs $f $modules)
}

# The .nu files (relative) that what root runs imports, followed transitively as nu resolves a use or source.
def imports-reached [checkout: path, modules: record]: nothing -> list<string> {
    let prefix = $"($checkout)/"
    let dirs = $SYSTEM_PATHS | each {|p| $checkout | path join $p } | where ($it | path exists)
    let map = imports-map $dirs ($checkout | path join scripts lib)
    mut todo = $map | columns | where {|f| root-runs ($f | str replace $prefix "") $modules }
    mut seen = $todo
    while ($todo | is-not-empty) {
        let found = $map | get --optional ($todo | first) | default [] | where $it not-in $seen
        $seen = $seen ++ $found
        $todo = ($todo | skip 1) ++ $found
    }
    $seen | where ($it | str starts-with $prefix) | each { str replace $prefix "" }
}

# Of the paths differing from root's copy, those its next entry acts on: what root runs, trust files, their imports.
export def root-acts-on [checkout: path, recorded: list<string>, paths: list<string>]: nothing -> list<string> {
    # what lies outside SYSTEM_PATHS is never in the copy
    let paths = $paths | where {|f| ($f | path split | first) in $SYSTEM_PATHS }
    if ($paths | is-empty) { return [] }
    let base = $checkout | path expand
    # recorded: a module whose system verb is gone still counts
    let modules = module-dirs-root $base $recorded
    let trust = trust-files $base
    let run = $paths | where {|f| $f in $trust or (root-runs $f $modules) }
    # a user-only module's other files ride along with the next entry something else makes due
    let rest = $paths | where {|f| $f not-in $run and ($f | str ends-with ".nu") }
    if ($rest | is-empty) { return $run }
    let reached = imports-reached $base $modules
    $run ++ ($rest | where $it in $reached)
}

# The ids of the modules root holds a system record of.
export def system-recorded []: nothing -> list<string> {
    let dir = $SYSTEM_STATE | path join modules
    glob ($dir | path join "**" system.nuon) | each { path dirname | path relative-to $dir }
}

# Every file the root copy holds, by git's view; --others adds the git-ignored local platform, which root must load.
export def system-files [checkout: path, which: string, --roots: record]: nothing -> list<string> {
    # non-.nu files of a module root never runs stay out, so app state written after the pack leaves the copy current
    let roots = if $roots == null { system-roots $checkout } else { $roots }
    let modules = $roots.modules
    let trust = $roots.trust
    let local = if $which == "--others" { $PLATFORM_REPO_LOCAL } else { [] }
    ^git -C $checkout ls-files -z $which --exclude-standard --deduplicate -- ...$SYSTEM_PATHS
    | split row (char nul) | append $local | uniq | where {|f| $f != "" and ($checkout | path join $f | path type) == "file" }
    | append (private-files $checkout $which)
    | where {|f| $f in $trust or (root-reads $f $modules) }
}

# What system-files filters by, worked out once for a caller listing both tracked and untracked files.
export def system-roots [checkout: path]: nothing -> record {
    {modules: (module-dirs-root $checkout), trust: (trust-files $checkout)}
}

# The secrets the system layer may read: each meta.secrets and the wireguard configs, never outside keys/.
export def system-secrets [repo: path, wireguard: any]: nothing -> list<string> {
    let host = sys host | get hostname
    let declared = modules-discover $repo [] | each { $in.meta.secrets? | default [] } | flatten | str replace --all "{host}" $host
    let names = $declared | append ([$wireguard] | flatten | compact | where $it != "") | uniq
    let outside = $names | where {|n| ($n | str starts-with "/") or ($n | path split | any { $in == ".." }) }
    if ($outside | is-not-empty) { error make {msg: $"secrets outside keys/: ($outside | str join ' ')"} }
    $names
}

# Refused only when HEAD is behind the copy (no rollback); a copy commit gone from history only warns.
export def system-pack [checkout: path, copy: path = $SYSTEM_REPO]: nothing -> binary {
    let head = ^git -C $checkout rev-parse HEAD | str trim
    let source = $copy | path join .source
    if ($source | path exists) {
        let old = open --raw $source | str trim
        let ancestor = {|a, b| succeeds git -C $checkout merge-base --is-ancestor $a $b }
        if $old != $head and not (do $ancestor $old $head) {
            if (do $ancestor $head $old) { error make {msg: $"($copy) is at ($old), ahead of ($checkout)'s HEAD ($head); keeping it, pull first"} }
            log-warn $"($copy) was at ($old), which ($checkout)'s history no longer has; replacing it with ($head)"
        }
    }
    let roots = system-roots $checkout
    let tracked = system-files $checkout "--cached" --roots $roots
    let untracked = system-files $checkout "--others" --roots $roots | where $it not-in $tracked
    if $ENTRY not-in $tracked and $ENTRY not-in $untracked { error make {msg: $"($checkout) lists no ($ENTRY), not packing"} }
    tmp-dir-run {|dir|
        let tar = $dir | path join repo.tar
        $tracked | str join (char nul) | ^tar -C $checkout --no-recursion --null -T - --mode=go=u,go-w -cf $tar
        # untracked new modules apply before their commit; their mode as is, so a 600 file never turns world-readable
        if ($untracked | is-not-empty) { $untracked | str join (char nul) | ^tar -C $checkout --no-recursion --null -T - --mode=go-w -rf $tar }
        open --raw $tar | into binary
    }
}

# Whether repo's entry parses, nothing run; a root copy whose entry does not parse could never unpack its replacement.
export def entry-parses [repo: path]: nothing -> bool {
    let run = ^(nu-bin) --no-config-file --ide-check $PARSE_CHECK_LIMIT ($repo | path join $ENTRY) | complete
    $run.exit_code == 0 and not ($run.stdout | lines | any {|l| (try { $l | from json | get --optional severity } catch { null }) == "Error" })
}

# How repo's entry takes the run id of `apply`: positional, flag, or none; read from its text, the copy is world-readable.
export def entry-run-form [repo: path]: nothing -> string {
    let text = try { open --raw ($repo | path join $ENTRY) } catch { "" }
    if ($text | str contains $ENTRY_RUN_POSITIONAL) { "positional" } else if ($text | str contains $ENTRY_RUN_FLAG) { "flag" } else { "none" }
}

# Extracts the tar beside copy and swaps it in only when complete, so a run never sees a half-written copy.
export def system-unpack [copy: path, sha: string]: binary -> nothing {
    if not ($sha =~ '^[0-9a-f]{40}$') { error make {msg: $"($sha) is not a commit sha"} }
    let next = $"($copy).new"
    rm --recursive --force $next
    mkdir $next
    ^chmod 700 $next
    $in | ^tar -x --no-same-owner --no-same-permissions -C $next -f -
    if not ($next | path join $ENTRY | path exists) { error make {msg: $"the archive holds no ($ENTRY)"} }
    if not (entry-parses $next) {
        rm --recursive --force $next
        error make {msg: $"the archive's ($ENTRY) does not parse, ($copy) stays as it was: nu --ide-check ($PARSE_CHECK_LIMIT) ($ENTRY) names the error"}
    }
    $"($sha)\n" | save ($next | path join .source)
    let secrets = $next | path join $SECRETS_PREFIX
    let private = if ($secrets | path exists) { ^find $secrets -type f -print0 | split row (char nul) | where $it != "" | path relative-to $next } else { [] }
    secrets-digest $next $private | save ($next | path join $SECRETS_DIGEST)
    ^chmod -R go-w $next
    if ($secrets | path exists) { ^chmod -R go= $secrets }
    ^chmod 755 $next
    path-swap $next $copy
}

# The system secrets this checkout holds in plaintext: their dir and their names in it.
def secrets-plain [checkout: path, wireguard: any]: nothing -> record {
    let dir = if ($checkout | path join configs secrets keys | path exists) { $checkout | path join configs secrets keys } else { $checkout }
    {dir: $dir, names: (system-secrets $checkout $wireguard | where {|n| secret-is-plaintext ($dir | path join $n) })}
}

# The digest root records of the secrets system-archive would hand it now.
export def system-secrets-digest [checkout: path, wireguard: any]: nothing -> string {
    let plain = secrets-plain $checkout $wireguard
    secrets-digest $plain.dir $plain.names
}

# The repo tar and the plaintext system secrets, flat as DOTFILES_SECRETS/<file>, in one tar for system-apply.
export def system-archive [checkout: path, wireguard: any, copy: path = $SYSTEM_REPO]: nothing -> binary {
    let repo = system-pack $checkout $copy
    let plain = secrets-plain $checkout $wireguard
    # the plaintext secrets stay on the per-user tmpfs where there is one (the install chain's unit has none)
    let runtime = xdg runtime
    tmp-dir-run --parent (if ($runtime | path exists) { $runtime }) {|work|
        $repo | save --raw ($work | path join repo.tar)
        $plain.names | str join (char nul) | ^tar -C $plain.dir -c --null -T - -f - | save --raw ($work | path join secrets.tar)
        ^tar -C $work -cf - repo.tar secrets.tar
    }
}
