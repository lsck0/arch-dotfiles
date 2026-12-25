# git-crypt plaintext checks and the owner gate.

use std/assert
use profile.nu [profile-has profile-owner]
use state.nu [dir-create]

const GITCRYPT_MAGIC = 0x[00 47 49 54 43 52 59 50 54]
export const OWNER_WITNESS = "configs/secrets/keys/pgp/private.asc"
const KEYS_PUBLIC = ['*.pub' '*public*']
const SECRET_KINDS = [keys state]
# in a dir the repo seeded from secrets: a backup from it carries no unseeded live state over the repo's
export const SECRET_SEED_MARKER = ".from-secrets"
# a generated password's random bytes, 48 hex characters
const SECRET_GENERATE_BYTES = 24
# what git-crypt writes: a zero byte, GITCRYPT
const GITCRYPT_MAGIC_BYTES = 9



# Whether the bytes are a locked git-crypt blob (those start with "\0GITCRYPT").
export def secret-bytes-locked []: binary -> bool {
    let bytes = $in
    assert (($GITCRYPT_MAGIC | bytes length) == $GITCRYPT_MAGIC_BYTES) $"secret-bytes-locked: ($GITCRYPT_MAGIC) is not git-crypt's mark"
    $bytes | bytes starts-with $GITCRYPT_MAGIC
}

# True when the file exists and is not a locked git-crypt blob.
export def secret-is-plaintext [file: path]: nothing -> bool {
    assert ($file != "") "secret-is-plaintext: no file named"
    if not ($file | path exists) { return false }
    not (open --raw $file | first ($GITCRYPT_MAGIC | bytes length) | into binary | secret-bytes-locked)
}

# Whether configs/secrets/ is fetched and unlocked: a profile with secrets; as root the caller decided.
export def secrets-wanted []: nothing -> bool {
    (is-admin) or (profile-has secrets)
}

# The full owner gate: the secrets profile is selected AND the owner's YubiKey has unlocked it.
export def owner-unlocked []: nothing -> bool {
    assert ($env.DOTFILES? != null) "owner-unlocked: asked outside a run, DOTFILES is unset"
    (profile-has secrets) and (secret-is-plaintext ($env.DOTFILES | path join $OWNER_WITNESS))
}

# The owner gate of a system verb, which reads no profile: root from the secrets handed in, a user from the witness.
export def owner-system-unlocked []: nothing -> bool {
    if not (profile-owner) { return false }
    let handed = $env.DOTFILES_SECRETS? | default ""
    assert ($handed == "" or ($handed | str starts-with "/")) $"owner-system-unlocked: ($handed) depends on the working directory"
    if $handed != "" { return (glob ($handed | path join "**" "*") --no-dir | is-not-empty) }
    assert ($env.DOTFILES? != null) "owner-system-unlocked: asked outside a run, DOTFILES is unset"
    secret-is-plaintext ($env.DOTFILES | path join $OWNER_WITNESS)
}

# The streamed root secret, or a path that never exists without the secrets.
export def system-secret [...parts: string]: nothing -> path {
    assert ($parts | is-not-empty) "system-secret: the whole secrets dir for one secret"
    # path join starts over at an absolute part
    assert ($parts | all { $in !~ '^/|^$' }) $"system-secret: an absolute or empty part in ($parts | str join ', ')"
    assert (".." not-in ($parts | path split | flatten)) $"system-secret: ($parts | str join '/') leaves the secrets"
    $env.DOTFILES_SECRETS? | default --empty "/nonexistent" | path join ...$parts
}

# keys/ and every private file in it readable by the owner alone, dotfiles included: git checks them out 644.
export def secrets-keys-chmod [secrets: path]: nothing -> nothing {
    assert ($secrets | str starts-with "/") $"secrets-keys-chmod: ($secrets) depends on the working directory"
    let keys = $secrets | path join keys
    if not ($keys | path exists) { return }
    ^chmod 700 $keys
    ^find $keys -type f ...($KEYS_PUBLIC | each { [! -name $in] } | flatten) -exec chmod 600 '{}' +
    assert ((ls --long --directory $keys | get 0.mode) == "rwx------") $"secrets-keys-chmod: ($keys) is open to others"
}

# The repo's secret of app under configs/secrets/<keys|state>, parts below it.
export def secret-path [kind: string, app: string, ...parts: string]: nothing -> path {
    if $kind not-in $SECRET_KINDS { error make {msg: $"secret-path: ($kind) is none of ($SECRET_KINDS | str join ', ')"} }
    assert ($env.DOTFILES | str starts-with "/") $"secret-path: ($env.DOTFILES) depends on the working directory"
    assert ([$app ...$parts] | all { $in !~ '^/|^$' }) $"secret-path: an absolute or empty part in ($app) ($parts | str join ' ')"
    assert (".." not-in ([$app ...$parts] | path split | flatten)) $"secret-path: ($app) ($parts | str join ' ') leaves the secrets"
    $env.DOTFILES | path join configs secrets $kind $app ...$parts
}

# A new file of render's text around a random password, 0600 before the password lands; an existing one stays.
export def secret-file-generate [file: path, render: closure]: nothing -> nothing {
    assert ($file | str starts-with "/") $"secret-file-generate: ($file) depends on the working directory"
    if ($file | path exists) { return }
    # rendered before the file exists: a failed openssl or render leaves no empty file that later runs keep
    let password = ^openssl rand -hex $SECRET_GENERATE_BYTES | str trim
    assert (($password | str length) == 2 * $SECRET_GENERATE_BYTES) $"secret-file-generate: a password of ($password | str length) characters"
    let text = do $render $password
    assert ($text | str contains $password) $"secret-file-generate: the text for ($file) lacks its password"
    dir-create ($file | path dirname)
    ^install -m 600 /dev/null $file
    assert ((ls --long $file | get 0.mode) == "rw-------") $"secret-file-generate: ($file) is open to others before the password lands"
    $text | save --force $file
}

# Marks dir as seeded from secrets, which lets secret-seed-guard pass its backups.
export def secret-seed-mark [dir: path]: nothing -> nothing {
    assert ($dir | str starts-with "/") $"secret-seed-mark: ($dir) depends on the working directory"
    dir-create $dir
    touch ($dir | path join $SECRET_SEED_MARKER)
    assert ($dir | path join $SECRET_SEED_MARKER | path exists) $"secret-seed-mark: ($dir) is not marked"
}

# Before a backup: fails when unseeded live state at witness would overwrite the repo's; without live state marks dir.
export def secret-seed-guard [dir: path, witness: path]: nothing -> nothing {
    assert ($witness != $dir) $"secret-seed-guard: ($dir) as its own witness, there from the first start on"
    let marker = $dir | path join $SECRET_SEED_MARKER
    if ($marker | path exists) { return }

    if ($witness | path exists) {
        error make {msg: $"($dir) was not seeded from secrets; dot apply --user seeds it, or touch ($marker) to keep the live state"}
    }

    secret-seed-mark $dir
}
