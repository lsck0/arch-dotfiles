# Root runs only its own copy: the user packs repo and secrets, the root copy unpacks them. One exception, the seed
# (run.nu SYSTEM_SEED, sudo at a terminal only, when root's copy has no entry or one that does not parse): root nu
# loads system.nu from the user's checkout (-I <checkout>/scripts/lib) to unpack the first copy.

use std/assert
use log.nu *
use state.nu [dir-create SYSTEM_REPO SYSTEM_STATE nu-bin tmp-dir-run xdg path-swap files-under]
use secrets.nu [secret-is-plaintext]
use platform.nu [PLATFORM_REPO_LOCAL]
use modules.nu [modules-discover modules-root-run imports-map]
use proc.nu [succeeds]

const BOOTSTRAP = "bootstrap.sh"
const SYSTEM_PATHS = [$BOOTSTRAP configs migrations platforms profiles scripts]
# profiles/<name>.options.nuon: profile-load reads it, root never does
const PROFILE_OPTIONS_PATH = '^profiles/[^/]+\.options\.nuon$'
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
const COMMIT = '^([0-9a-f]{40}|[0-9a-f]{64})$'
const LISTS = ["--cached" "--others"]
# git-crypt's plaintext: it reaches root as system-archive's secrets, never in its copy
const SECRETS_KEYS_PREFIX = "configs/secrets/keys/"

# The value of a NAME=value line in bootstrap.sh, the one source of the url and signing key.
export def bootstrap-const [repo: path, name: string, value: string = '\S+']: nothing -> string {
    assert ($name =~ '^[A-Z][A-Z_]*$') $"bootstrap-const: ($name) would be read as a regex"
    let found = open --raw ($repo | path join $BOOTSTRAP) | parse --regex ('(?m)^' + $name + '=(?<v>' + $value + ')$') | get v
    if ($found | length) != 1 { error make {msg: $"($BOOTSTRAP) has no single ($name)=($value)"} }
    assert ($found.0 !~ '\n') $"bootstrap-const: ($name) spans lines"
    $found.0
}

# The primary fingerprint the verify argv's gpg status lines report on a keyring of key alone, run as login as; "" when it fails.
export def signature-signer [key: path, verify: list<string>, --as: string]: nothing -> string {
    # gpg and the verify command run with another working directory in mind than root's
    assert ($key | str starts-with "/") $"signature-signer: ($key) depends on the working directory"
    assert ($verify | is-not-empty) "signature-signer: nothing to verify"
    assert ($as != "") "signature-signer: a login without a name"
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

        $"($status.stdout)\n($status.stderr)" | lines | parse --regex '^\[GNUPG:\] VALIDSIG .* (?<primary>[0-9A-F]{40})$'
        | get --optional 0.primary | default ""
    }
}

# What adduser verifies a new login's checkout with, read by root outside any module: bootstrap.sh and its key.
def trust-files [checkout: path]: nothing -> list<string> {
    if not ($checkout | path join $BOOTSTRAP | path exists) { return [] }
    let key = bootstrap-const $checkout SIGNING_KEY_FILE
    assert ($key !~ '^/|(^|/)\.\.(/|$)') $"trust-files: the signing key ($key) lies outside the checkout"
    [$BOOTSTRAP $key]
}

# The secrets group's module files (never keys/), which ride in the root copy like configs/.
def private-files [checkout: path, which: string]: nothing -> list<string> {
    assert ($which in $LISTS) $"private-files: git ls-files takes no ($which) here"
    let dir = $checkout | path join configs secrets
    if not ($dir | path join .git | path exists) { return [] }

    let files = ^git -C $dir ls-files -z $which --exclude-standard --deduplicate | split row (char nul)
    | where {|f|
        let parts = $f | path split
        let module = $f != "" and ($parts | length) > 1 and $parts.0 != keys and ($dir | path join $parts.0 mod.nu | path exists)
        $module and ($dir | path join $f | path type) == "file" and (secret-is-plaintext ($dir | path join $f))
    }
    | each { $"($SECRETS_PREFIX)($in)" }

    assert ($files | all { not ($in | str starts-with $SECRETS_KEYS_PREFIX) }) $"private-files: ($SECRETS_KEYS_PREFIX) would reach root's copy"
    $files
}

# One sha256 over the secrets group's files, which the root copy keeps root-only, so the user compares unread.
export def secrets-digest [dir: path, files: list<string>]: nothing -> string {
    assert (($files | uniq | length) == ($files | length)) $"secrets-digest: a file twice under ($dir)"
    assert ($files | all { not ($in | str starts-with "/") }) $"secrets-digest: an absolute path under ($dir) digests differently elsewhere"
    $files | sort | each {|f| $"(open --raw ($dir | path join $f) | hash sha256)  ($f)" } | str join "\n" | hash sha256
}

# Each module dir under configs/ and whether root runs any of its hooks; the ids in also count as if it did.
def module-dirs-root [checkout: path, also: list<string> = []]: nothing -> record {
    let base = $checkout | path expand
    let modules = modules-discover $base [] | where group != ""
    let root = modules-root-run $modules | append $also
    let dirs = $modules | each {|m| [($m.dir | path relative-to $base) ($m.id in $root)] } | into record
    assert (($dirs | columns | length) == ($modules | length)) $"module-dirs-root: two modules in one dir under ($base)"
    assert ($dirs | columns | all { str starts-with "configs/" }) $"module-dirs-root: a module outside ($base)/configs"
    $dirs
}

# The nearest module dir (module-dirs-root's key) f sits in, null outside every module under configs/.
def module-dir [f: string, modules: record]: nothing -> any {
    # an absolute path ends at / and never at "", so the walk up would not end
    assert (not ($f | str starts-with "/")) $"module-dir: ($f) is not relative to the checkout"
    mut dir = $f | path dirname

    while $dir not-in ["" "."] {
        if ($modules | get --optional $dir) != null { return $dir }
        $dir = $dir | path dirname
    }

    null
}

# Whether root runs f: anything outside a module under configs/ (scripts/ whole) but a profile's option values, which
# only the user layer reads, and every file of a root-run module.
def root-runs [f: string, modules: record]: nothing -> bool {
    if $f =~ $PROFILE_OPTIONS_PATH { return false }
    let dir = module-dir $f $modules
    $dir == null or ($modules | get $dir)
}

# Whether root can read f: what it runs, and any .nu file (a root-run module may import it).
def root-reads [f: string, modules: record]: nothing -> bool {
    ($f | str ends-with ".nu") or (root-runs $f $modules)
}

# The .nu files (relative) that what root runs imports, followed transitively as nu resolves a use or source.
def imports-reached [checkout: path, modules: record]: nothing -> list<string> {
    assert ($checkout | str starts-with "/") $"imports-reached: ($checkout) is no prefix of an absolute import"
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

    let reached = $seen | where ($it | str starts-with $prefix) | each { str replace $prefix "" }
    assert ($reached | all { not ($in | str starts-with "/") }) $"imports-reached: a path not relative to ($checkout)"
    $reached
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

    let acted = $run ++ ($rest | where $it in $reached)
    assert ($acted | all { $in in $paths }) "root-acts-on: a path that does not differ"
    assert (($acted | uniq | length) == ($acted | length)) "root-acts-on: a path twice"
    $acted
}

export def system-recorded []: nothing -> list<string> {
    let dir = $SYSTEM_STATE | path join modules
    let recorded = glob ($dir | path join "**" system.nuon) | each { path dirname | path relative-to $dir }
    assert ($recorded | all { not ($in | str starts-with "/") }) $"system-recorded: a record outside ($dir)"
    $recorded
}

# Every file the root copy holds, by git's view; --others adds the git-ignored local platform, which root must load.
export def system-files [checkout: path, which: string, --roots: record]: nothing -> list<string> {
    assert ($which in $LISTS) $"system-files: git ls-files takes no ($which) here"
    # non-.nu files of a module root never runs stay out, so app state written after the pack leaves the copy current
    let roots = if $roots == null { system-roots $checkout } else { $roots }
    let modules = $roots.modules
    let trust = $roots.trust
    let local = if $which == "--others" { $PLATFORM_REPO_LOCAL } else { [] }

    let files = ^git -C $checkout ls-files -z $which --exclude-standard --deduplicate -- ...$SYSTEM_PATHS
    | split row (char nul) | append $local | uniq | where {|f| $f != "" and ($checkout | path join $f | path type) == "file" }
    | append (private-files $checkout $which)
    | where {|f| $f in $trust or (root-reads $f $modules) }
    assert ($files | all { not ($in | str starts-with $SECRETS_KEYS_PREFIX) }) $"system-files: ($SECRETS_KEYS_PREFIX) would reach root's copy"
    assert ($files | all { $in !~ $PROFILE_OPTIONS_PATH }) "system-files: root's copy would hold a login's options, which root never reads"
    $files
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

    assert ($names | all { not ($in | str contains "{host}") }) $"system-secrets: a host placeholder left in ($names | str join ' ')"
    $names
}

# Refused only when HEAD is behind the copy (no rollback); a copy commit gone from history only warns.
export def system-pack [checkout: path, copy: path = $SYSTEM_REPO]: nothing -> binary {
    assert ($copy | str starts-with "/") $"system-pack: ($copy) depends on the working directory"
    let head = ^git -C $checkout rev-parse HEAD | str trim
    assert ($head =~ $COMMIT) $"system-pack: git calls ($checkout)'s HEAD '($head)'"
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
    assert (($tracked | uniq | length) == ($tracked | length)) "system-pack: a file packed twice"

    tmp-dir-run {|dir|
        let tar = $dir | path join repo.tar
        $tracked | str join (char nul) | ^tar -C $checkout --no-recursion --null -T - --mode=go=u,go-w -cf $tar
        # untracked new modules apply before their commit; their mode as is, so a 600 file never turns world-readable
        if ($untracked | is-not-empty) { $untracked | str join (char nul) | ^tar -C $checkout --no-recursion --null -T - --mode=go-w -rf $tar }
        let packed = open --raw $tar | into binary
        assert (($packed | bytes length) > 0) $"system-pack: tar packed nothing of ($tracked | length) files"
        $packed
    }
}

# Whether repo's entry parses, nothing run; a root copy whose entry does not parse could never unpack its replacement.
export def entry-parses [repo: path]: nothing -> bool {
    assert ($repo | str starts-with "/") $"entry-parses: ($repo) depends on the working directory"
    let run = ^(nu-bin) --no-config-file --ide-check $PARSE_CHECK_LIMIT ($repo | path join $ENTRY) | complete
    $run.exit_code == 0 and not ($run.stdout | lines | any {|l| (try { $l | from json | get --optional severity } catch { null }) == "Error" })
}

# Extracts the tar beside copy and swaps it in only when complete, so a run never sees a half-written copy.
export def system-unpack [copy: path, sha: string]: binary -> nothing {
    let archive = $in
    assert ($copy | str starts-with "/") $"system-unpack: ($copy) depends on the working directory"
    assert (($copy | path dirname) != "/") $"system-unpack: ($copy) and what is beside it would be replaced"
    if not ($sha =~ '^[0-9a-f]{40}$') { error make {msg: $"($sha) is not a commit sha"} }
    let next = $"($copy).new"
    rm --recursive --force $next
    dir-create $next
    ^chmod 700 $next
    $archive | ^tar -x --no-same-owner --no-same-permissions -C $next -f -
    if not ($next | path join $ENTRY | path exists) { error make {msg: $"the archive holds no ($ENTRY)"} }

    if not (entry-parses $next) {
        rm --recursive --force $next
        let names_it = $"nu --ide-check ($PARSE_CHECK_LIMIT) ($ENTRY) names the error"
        error make {msg: $"the archive's ($ENTRY) does not parse, ($copy) stays as it was: ($names_it)"}
    }

    $"($sha)\n" | save ($next | path join .source)
    let secrets = $next | path join $SECRETS_PREFIX
    let private = if ($secrets | path exists) { files-under $secrets | path relative-to $next } else { [] }

    assert ($private | all { str starts-with $SECRETS_PREFIX }) $"system-unpack: a private file outside ($SECRETS_PREFIX)"
    secrets-digest $next $private | save ($next | path join $SECRETS_DIGEST)
    ^chmod -R go-w $next
    if ($secrets | path exists) { ^chmod -R go= $secrets }
    ^chmod 755 $next
    # all before the swap: the copy in place stays root's last good one
    let recorded = open --raw ($next | path join .source) | str trim
    assert ($recorded == $sha) $"system-unpack: the copy would say ($recorded), not ($sha)"
    let mode = if ($secrets | path exists) { ls --long --directory ($secrets | path expand) | get 0.mode } else { "rwx------" }
    assert ($mode ends-with "------") $"system-unpack: ($secrets) is open to others: ($mode)"
    path-swap $next $copy
}

# The system secrets this checkout holds in plaintext: their dir and their names in it.
def secrets-plain [checkout: path, wireguard: any]: nothing -> record {
    assert ($checkout | str starts-with "/") $"secrets-plain: ($checkout) depends on the working directory"
    let dir = if ($checkout | path join configs secrets keys | path exists) { $checkout | path join configs secrets keys } else { $checkout }
    {dir: $dir, names: (system-secrets $checkout $wireguard | where {|n| secret-is-plaintext ($dir | path join $n) })}
}

# The digest root records of the secrets system-archive would hand it now.
export def system-secrets-digest [checkout: path, wireguard: any]: nothing -> string {
    let plain = secrets-plain $checkout $wireguard
    let digest = secrets-digest $plain.dir $plain.names
    assert ($digest =~ '^[0-9a-f]{64}$') $"system-secrets-digest: '($digest)' is no sha256"
    $digest
}

# The repo tar and the plaintext system secrets, flat as DOTFILES_SECRETS/<file>, in one tar for system-apply.
export def system-archive [checkout: path, wireguard: any, copy: path = $SYSTEM_REPO]: nothing -> binary {
    let repo = system-pack $checkout $copy
    let plain = secrets-plain $checkout $wireguard
    # the plaintext secrets stay on the per-user tmpfs where there is one (the install chain's unit has none)
    assert (($repo | bytes length) > 0) $"system-archive: an empty copy of ($checkout)"
    let runtime = xdg runtime

    tmp-dir-run --parent (if ($runtime | path exists) { $runtime }) {|work|
        $repo | save --raw ($work | path join repo.tar)
        $plain.names | str join (char nul) | ^tar -C $plain.dir -c --null -T - -f - | save --raw ($work | path join secrets.tar)
        ^tar -C $work -cf - repo.tar secrets.tar
    }
}
