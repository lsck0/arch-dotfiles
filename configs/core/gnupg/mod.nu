use module.nu *
use proc.nu [succeeds]
use std/assert

# needs Qt6/KF6, which only the desktop group installs; the generic pinentry where it is absent (wsl, headless)
const PINENTRY_QT = "/usr/bin/pinentry-qt"
const PINENTRY = "/usr/bin/pinentry"

export const meta = {
    packages: {pacman: [gpg-tui]}
    # the public keys: pubring.db under keyboxd (gnupg 2.4's default on a new home), pubring.kbx without it
    inputs: [~/.gnupg/pubring.kbx ~/.gnupg/public-keys.d/pubring.db ~/.gnupg/trustdb.gpg ~/.gnupg/private-keys-v1.d $PINENTRY_QT]
}

export const options = {
    cache_ttl: {
        type: int
        # a working day: the lock and suspend hook (desktop/hyprland's quickshell-lock-launch.nu) empties it sooner
        default: 28800
        doc: ("Seconds gpg-agent caches a passphrase after use before re-asking, gpg-agent.conf(5) default-cache-ttl; "
            + "a screen lock or suspend empties the cache")
        label: "Passphrase cache (s)"
        min: 0
        scope: user
    }
    cache_ttl_max: {
        type: int
        default: 86400
        doc: "Seconds gpg-agent caches a passphrase at most, however often it is used, gpg-agent.conf(5) max-cache-ttl"
        label: "Passphrase cache max (s)"
        min: 0
        scope: user
    }
}

def public-key [fpr: string]: nothing -> list<path> {
    assert ($fpr =~ '^[0-9A-F]{40}$') $"gnupg: ($fpr) is no full fingerprint, a short one matches a forged key too"
    let found = glob ($env.PWD | path join config *.pub.asc)
        | where {|f| ^gpg --show-keys --with-colons $f | lines | any { $in == $"fpr:::::::::($fpr):" } }
    assert equal ($found | length) 1 $"gnupg: config/ holds ($found | length) public keys for ($fpr)"
    $found
}

def identity [fpr: string]: nothing -> list {
    let private = secret-path keys pgp private.asc
    assert ($private | str contains /configs/secrets/keys/) $"gnupg: ($private) is not encrypted"
    let has_secret = succeeds gpg --batch --list-secret-keys $fpr
    let trusted = ^gpg --export-ownertrust | lines | any { $in == $"($fpr):6:" }
    let listed = succeeds gpg --batch --list-keys $fpr

    let steps = [
        (public-key $fpr | each { exec $"gpg-import ($in | path basename)" [gpg --batch --import $in] --done=$listed })
        (step gpg-trust $fpr --done=$trusted)
        (exec gpg-import-private [gpg --batch --import $private] --done=$has_secret)
        (step gpg-card-stubs --done=$has_secret)
        (step gpg-keyring-note --key $fpr)
    ]
    let steps = $steps | decls-flatten
    let imports = $steps | each { $in.key? | default "" } | where $it == $fpr
    assert equal ($imports | length) 1 "gnupg: the passphrase note is keyed by the key, or it returns with every change"
    assert ($steps | where kind == exec | all { "--batch" in $in.argv }) "gnupg: an import that may stop at a prompt"
    assert ("--import" in $steps.0.argv) "gnupg: trust is set on a key gpg does not hold yet"
    $steps
}

# once per key: after a screen lock emptied gpg-agent's cache, only a passphrase in the login keyring signs unasked
export def gpg-keyring-note []: nothing -> nothing {
    print ("note: gnupg: gpg asks for the signing key's passphrase again after every screen lock until \"save in "
        + "password manager\" is ticked once in its pinentry dialog")
}

export def gpg-trust [fpr: string]: nothing -> nothing {
    assert ($fpr =~ '^[0-9A-F]{40}$') $"gpg-trust: ($fpr) is no fingerprint"
    $"($fpr):6:\n" | ^gpg --import-ownertrust
    let trusted = ^gpg --export-ownertrust | lines | any { $in == $"($fpr):6:" }
    assert $trusted $"gpg-trust: gpg does not list ($fpr) as ultimately trusted"
}

export def gpg-card-stubs []: nothing -> nothing {
    # no card plugged in is expected: its stubs come with the first card-status once it is
    try { ^gpg --card-status o+e>| ignore }
}

export def link [cfg: record] {
    let dir = $nu.home-dir | path join .gnupg
    # the owner's key is present only when unlocked: no default-key on profile selection alone
    let fpr = if (owner-unlocked) { (profile-load).gpg_fingerprint } else { "" }
    let default_key = if $fpr == "" { "" } else { $"default-key ($fpr)\n" }
    let conf = open --raw config/gpg.conf
    assert ($conf | str ends-with "\n") "gnupg: default-key would continue gpg.conf's last line"
    assert not ($conf =~ '(?m)^default-key') "gnupg: gpg.conf names a key on a machine without the owner's"

    let declared = [
        (exec gnupg-dir [install -d -m 700 $dir] --creates $dir)
        # reload keeps cached keys; scdaemon reads its config only at start
        (file-render config/gpg-agent.conf ($dir | path join gpg-agent.conf) {
            CACHE_TTL: $cfg.cache_ttl, CACHE_TTL_MAX: $cfg.cache_ttl_max
            PINENTRY: (if ($PINENTRY_QT | path exists) { $PINENTRY_QT } else { $PINENTRY })
        }
            --then [gpgconf --reload gpg-agent])
        (file-copy config/scdaemon.conf ($dir | path join scdaemon.conf) --then [gpgconf --kill scdaemon])
        (file-text ($dir | path join gpg.conf) $"($conf)($default_key)" --mode 600)
        (if $fpr != "" { identity $fpr })
    ]
    let agent = $declared | decls-flatten | where target ends-with gpg-agent.conf | get 0.content
    assert not ($agent =~ '@[A-Z_]+@') "gnupg: gpg-agent.conf holds a placeholder without a value"
    # gpg-agent refuses to start on a pinentry it cannot run
    assert ($agent =~ '(?m)^pinentry-program /usr/bin/pinentry') "gnupg: gpg-agent.conf names no pinentry"
    $declared
}
