# git-crypt plaintext checks and the owner gate.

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

# Whether the bytes are a locked git-crypt blob (those start with "\0GITCRYPT").
export def secret-bytes-locked []: binary -> bool {
    $in | bytes starts-with $GITCRYPT_MAGIC
}

# True when the file exists and is not a locked git-crypt blob.
export def secret-is-plaintext [file: path]: nothing -> bool {
    if not ($file | path exists) { return false }
    not (open --raw $file | first ($GITCRYPT_MAGIC | bytes length) | into binary | secret-bytes-locked)
}

# Whether configs/secrets/ is fetched and unlocked: a profile with secrets; as root the caller decided.
export def secrets-wanted []: nothing -> bool {
    (is-admin) or (profile-has secrets)
}

# The full owner gate: the secrets profile is selected AND the owner's YubiKey has unlocked it.
export def owner-unlocked []: nothing -> bool {
    (profile-has secrets) and (secret-is-plaintext ($env.DOTFILES | path join $OWNER_WITNESS))
}

# The owner gate of a system verb, which reads no profile: root from the secrets handed in, a user from the witness.
export def owner-system-unlocked []: nothing -> bool {
    if not (profile-owner) { return false }
    let handed = $env.DOTFILES_SECRETS? | default ""
    if $handed != "" { return (glob ($handed | path join "**" "*") --no-dir | is-not-empty) }
    secret-is-plaintext ($env.DOTFILES | path join $OWNER_WITNESS)
}

# The streamed root secret, or a path that never exists without the secrets.
export def system-secret [...parts: string]: nothing -> path {
    $env.DOTFILES_SECRETS? | default --empty "/nonexistent" | path join ...$parts
}

# keys/ and every private file in it readable by the owner alone, dotfiles included: git checks them out 644.
export def secrets-keys-chmod [secrets: path]: nothing -> nothing {
    let keys = $secrets | path join keys
    if not ($keys | path exists) { return }
    ^chmod 700 $keys
    ^find $keys -type f ...($KEYS_PUBLIC | each { [! -name $in] } | flatten) -exec chmod 600 '{}' +
}

# The repo's secret of app under configs/secrets/<keys|state>, parts below it.
export def secret-path [kind: string, app: string, ...parts: string]: nothing -> path {
    if $kind not-in $SECRET_KINDS { error make {msg: $"secret-path: ($kind) is none of ($SECRET_KINDS | str join ', ')"} }
    $env.DOTFILES | path join configs secrets $kind $app ...$parts
}

# A new file of render's text around a random password, 0600 before the password lands; an existing one stays.
export def secret-file-generate [file: path, render: closure]: nothing -> nothing {
    if ($file | path exists) { return }
    # rendered before the file exists: a failed openssl or render leaves no empty file that later runs keep
    let text = do $render (^openssl rand -hex $SECRET_GENERATE_BYTES | str trim)
    dir-create ($file | path dirname)
    ^install -m 600 /dev/null $file
    $text | save --force $file
}

# Marks dir as seeded from secrets, which lets secret-seed-guard pass its backups.
export def secret-seed-mark [dir: path]: nothing -> nothing {
    dir-create $dir
    touch ($dir | path join $SECRET_SEED_MARKER)
}

# Before a backup: fails when unseeded live state at witness would overwrite the repo's; without live state marks dir.
export def secret-seed-guard [dir: path, witness: path]: nothing -> nothing {
    let marker = $dir | path join $SECRET_SEED_MARKER
    if ($marker | path exists) { return }

    if ($witness | path exists) {
        error make {msg: $"($dir) was not seeded from secrets; dot apply --user seeds it, or touch ($marker) to keep the live state"}
    }

    secret-seed-mark $dir
}
