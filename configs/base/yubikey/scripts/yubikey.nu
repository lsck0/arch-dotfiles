# `dot secrets unlock|lock|seal` and yubikey enrollment.

use std/assert
use ../../../../scripts/lib/profile.nu [profile-load]
use ../../../../scripts/lib/secrets.nu [secret-is-plaintext secrets-wanted secrets-keys-chmod]
use ../../../../scripts/lib/state.nu [SECRETS_ISSUE tmp-dir-run]

const REPO = path self ../../../..
const KEY_DIR = path self ../config
const OWNER_DIR = path self ../../../secrets/yubikey/config
const SECRETS = path self ../../../secrets
const SEALED_KEY = path self ../config/secrets.key.age
const WITNESS = path self ../../../secrets/keys/pgp/private.asc
const DOT = path self ../../../../scripts/dot.nu
const PAM_ORIGIN_OPTION = "base/pam.fido_origin"
const SSH_APPLICATION = "ssh:lsck0"
const AGE_SLOT = "1"
const TOUCH_WAIT = 30min
const TOUCH_ATTEMPT_S = "900"
const TOUCH_RETRY = 2sec
# a missed touch times out after seconds; failures this fast in a row are no touch's (offline, no matching identity)
const TOUCH_FAST = 5sec
const TOUCH_FAST_MAX = 3
const INIT_STEPS = [pins pgp ssh u2f age]
const PCSC_REFUSED = "PC/SC not available"
const GITHUB_OVER_SSH = "url.git@github.com:lsck0/.insteadOf=https://github.com/lsck0/"
const SECRETS_PULL = [submodule update --init configs/secrets]

# Clears the install chain's "still locked" login banner, best effort; else the next system apply does.
def secrets-issue-try-clear []: nothing -> nothing {
    assert ($SECRETS_ISSUE | str starts-with "/etc/issue.d/") $"secrets-issue-try-clear: root would remove ($SECRETS_ISSUE)"
    if ($SECRETS_ISSUE | path exists) { do { ^sudo -n rm -f $SECRETS_ISSUE } | complete | ignore }
}

def unwanted []: nothing -> bool {
    if (secrets-wanted) { return false }
    print "secrets: this profile has no secrets capability, configs/secrets/ is not pulled or unlocked"
    true
}

def heading [text: string]: nothing -> nothing { print $"\n== ($text)" }

# The origin base/pam writes into every pam_u2f line, so a key enrolled here matches whatever this machine sets.
def pam-origin []: nothing -> string {
    assert ($PAM_ORIGIN_OPTION =~ '^[^.]+[.][^.]+$') $"pam-origin: ($PAM_ORIGIN_OPTION) is not <module>.<option>"
    let origin = ^nu --no-config-file $DOT set $PAM_ORIGIN_OPTION --json --no-system
    | from json
    | get modules.0.options
    | where key == ($PAM_ORIGIN_OPTION | split row "." | last)
    | first
    | get value
    # pam compares it literally, and a login with a mapping for another origin falls back to the password
    if $origin !~ '^\S+$' { error make {msg: $"yubikey: ($PAM_ORIGIN_OPTION) is ($origin | to nuon)"} }
    $origin
}

# ykman reads the serial over FIDO HID; pcscd refuses a seatless session (ssh, install chain), so ccid can be false.
def card []: nothing -> record<present: bool, serial: string, ccid: bool> {
    let info = if (which ykman | is-empty) { {exit_code: 1} } else { do { ^ykman info } | complete }

    # a Security Key series key shows no serial: nothing to unlock with, so the gpg fallback
    let sn = $info.stdout? | default "" | lines | parse "Serial number: {sn}" | get --optional 0.sn | default "" | str trim
    if $info.exit_code != 0 or $sn == "" { return {present: false, serial: "", ccid: false} }

    # it names the key's files
    if $sn !~ '^\d+$' { error make {msg: $"yubikey: ykman gives the serial number ($sn)"} }

    {
        present: true
        serial: $sn
        ccid: ($info.stderr | str contains $PCSC_REFUSED | not $in)
    }
}

def recipient [identity: path]: nothing -> string {
    let key = open --raw $identity | lines | parse --regex '^#\s*Recipient: (?<r>.*)$' | get --optional 0.r
    if $key == null or $key !~ '^age1' { error make {msg: $"yubikey: ($identity) names no age recipient"} }
    $key
}

# --foreground: a background group stops on the tty read; the cap only guards a stalled network.
def with-touch [argv: list<string>]: nothing -> bool {
    assert ($argv | is-not-empty) "with-touch: nothing to run"
    assert ($"($TOUCH_ATTEMPT_S)sec" | into duration | $in < $TOUCH_WAIT) "with-touch: one attempt outlasts the whole wait"
    assert ($TOUCH_FAST_MAX > 1) "with-touch: one quick failure would end the wait"
    let deadline = (date now) + $TOUCH_WAIT
    mut fast = 0

    loop {
        let start = date now
        if (try { ^timeout --foreground $TOUCH_ATTEMPT_S ...$argv; true } catch { false }) { return true }

        $fast = if ((date now) - $start) < $TOUCH_FAST { $fast + 1 } else { 0 }
        if $fast >= $TOUCH_FAST_MAX or (date now) > $deadline { break }

        print ">>> not done, touch the YubiKey again when it blinks"
        sleep $TOUCH_RETRY
    }

    false
}

# Decrypt the passphrase-protected ssh stub once before the touch loop, or ssh asks every attempt.
def stub-decrypt [key_file: path]: nothing -> bool {
    # the passphrase comes off in place, and the committed stub must keep its own
    assert (($key_file | path dirname) != $KEY_DIR) $"stub-decrypt: ($key_file) is the committed stub"
    assert ($key_file | path exists) $"stub-decrypt: no ($key_file)"
    let probe = do { ^ssh-keygen -y -P "" -f $key_file } | complete
    if $probe.exit_code == 0 { return true }

    # any failure but a passphrase (the sk/fido provider, a bad read) must not loop on a passphrase prompt
    if not ($probe.stderr | str contains "passphrase") { return false }
    if ($env.DOTFILES_UNATTENDED? | is-not-empty) or not (is-terminal --stdin) { return false }

    print ">>> the YubiKey's ssh stub is passphrase-protected, type its passphrase"
    for _ in 1..3 {
        if (try { ^ssh-keygen -q -p -N "" -f $key_file; true } catch { false }) { return true }
    }

    false
}

# Runs body on an empty 600 file for a raw key, shredded afterwards; on the session's tmpfs, which a logout clears if
# a run is cut off, else /tmp.
def with-key-file [body: closure]: nothing -> nothing {
    let key = mktemp --tmpdir-path ($env.XDG_RUNTIME_DIR? | default --empty /tmp)
    assert ((ls --long $key | get 0.mode) == "rw-------") $"with-key-file: others could read ($key)"
    let failed = try { do $body $key; null } catch {|e| $e.msg }

    if ($key | path exists) { ^shred -u $key }
    assert (not ($key | path exists)) $"with-key-file: the raw key is still in ($key)"
    if $failed != null { error make {msg: $failed} }
}

# Without a key, git-crypt unlocks with gpg.
def crypt-unlock [key?: path]: nothing -> bool {
    # git would climb from the empty submodule dir into this repo
    assert (secrets-pulled) "crypt-unlock: configs/secrets is not checked out"
    assert ($key == null or ($key | path exists)) $"crypt-unlock: no key file ($key)"
    let ok = (do { ^git -C $SECRETS crypt unlock ...([$key] | compact) } | complete).exit_code == 0
    if $ok { secrets-keys-chmod $SECRETS; secrets-issue-try-clear }
    $ok
}

def secrets-pulled []: nothing -> bool {
    assert ($WITNESS | str starts-with $"($SECRETS)/") $"secrets-pulled: ($WITNESS) says nothing about ($SECRETS)"
    $SECRETS | path join .git | path exists
}

def fingerprint []: nothing -> string {
    let profile = profile-load
    if ($profile.gpg_fingerprint | is-empty) { error make {msg: $"yubikey: no gpg_fingerprint in ($profile.file)"} }
    # gpg takes anything shorter as a search
    if $profile.gpg_fingerprint !~ '^[0-9A-F]{40}$' {
        error make {msg: $"yubikey: gpg_fingerprint ($profile.gpg_fingerprint) in ($profile.file) is not a full fingerprint"}
    }
    $profile.gpg_fingerprint
}

# Reseals the git-crypt key to every enrolled key's age recipient plus recipients.txt.
export def yubikey-seal []: nothing -> nothing {
    if not (secrets-pulled) { error make {msg: "yubikey: configs/secrets is not pulled, there is no key to seal"} }
    let identities = glob ($KEY_DIR | path join "age-*.identity") | each { [-r (recipient $in)] } | flatten
    let file = $OWNER_DIR | path join recipients.txt
    let listed = ($file | path exists) and (open --raw $file | lines | any { $in !~ '^\s*(#|$)' })
    let recipients = $identities ++ (if $listed { [-R $file] } else { [] })

    # age reads a secret key there as an error, after git-crypt's key is already on disk
    if $listed and (open --raw $file | str contains "AGE-SECRET-KEY-") { error make {msg: $"yubikey: ($file) holds a secret key"} }
    if ($recipients | is-empty) {
        error make {msg: $"yubikey: no age identity in ($KEY_DIR) or recipients.txt entry in ($OWNER_DIR) to seal for"}
    }

    with-key-file {|key|
        ^git -C $SECRETS crypt export-key $key
        # the sealed copy is the only one left once the last clone is gone
        if (ls $key | get 0.size) == 0B { error make {msg: "yubikey: git-crypt exported an empty key, the sealed one stays"} }
        ^age -e ...$recipients -o $SEALED_KEY $key
    }
}

def card-has-pgp []: nothing -> bool {
    (^ykman openpgp info | str replace --all " " "") | str contains $"Fingerprint:(fingerprint)"
}

def pgp-to-card []: nothing -> nothing {
    if not (secret-is-plaintext $WITNESS) { error make {msg: "yubikey: the pgp key is locked, nothing to move onto the card"} }
    tmp-dir-run {|home|
        "disable-ccid\npcsc-shared\n" | save ($home | path join scdaemon.conf)

        try {
            ^gpg --homedir $home --import ($SECRETS | path join keys pgp/private.asc)
            print "gpg prompt: keytocard -> 1 (signature), key 1, keytocard -> 2 (encryption), save"
            # gpg exits non-zero after a quit without save although keytocard already wrote the card
            do { ^gpg --homedir $home --edit-key (fingerprint) } | complete | ignore
        }

        ^gpgconf --homedir $home --kill all
    } | ignore
}

def init-step [step: string, sn: string]: nothing -> nothing {
    assert ($sn =~ '^\d+$') $"init-step: ($sn | to nuon) is no serial number"
    match $step {
        pins => {
            if (^ykman fido info | lines | any { $in =~ '^PIN:.*Not set' }) {
                heading "FIDO2 PIN, needed once to create credentials, never for a touch"
                ^ykman fido access change-pin
            }

            heading "OpenPGP PINs: 'Enter PIN' wants the current one, 123456 (admin 12345678) until changed"
            ^ykman openpgp access change-pin
            ^ykman openpgp access change-admin-pin
        }
        pgp => {
            fingerprint | ignore
            heading "the profile's pgp key onto the card"

            if not (card-has-pgp) { pgp-to-card }
            if not (card-has-pgp) { error make {msg: $"yubikey: the card does not hold (fingerprint)"} }

            ^ykman openpgp keys set-touch sig on
            ^ykman openpgp keys set-touch dec on
        }
        ssh => {
            heading "ssh key, touch only; the committed stub gets a passphrase, the git-crypt copy none"

            let stub = $KEY_DIR | path join $"ssh-($sn)"
            let copy = $SECRETS | path join keys yubikey $"ssh-($sn)"

            (^ssh-keygen -t ed25519-sk -O resident -O $"application=($SSH_APPLICATION)" -N ""
                -C $"($env.USER)@yubikey-($sn)" -f $stub)

            # the copy the module installs as ~/.ssh/id_ed25519_sk, before the stub is encrypted
            mkdir ($copy | path dirname)
            ^install -m600 $stub $copy

            while (do { ^ssh-keygen -y -P "" -f $stub } | complete).exit_code == 0 {
                print "the stub is committed, give it a non-empty passphrase"
                ^ssh-keygen -p -f $stub
            }

            ^gh auth refresh -h github.com -s admin:public_key
            ^gh ssh-key add $"($stub).pub" --title $"yubikey-($sn)"
        }
        u2f => {
            heading "pam_u2f for sudo (a touch), reaches /etc/u2f_mappings on the next dot apply"

            let user = $env.USER
            let origin = pam-origin
            let line = ^pamu2fcfg -o $origin -i $origin -u $user | str trim
            if not ($line | str starts-with $"($user):") { error make {msg: $"yubikey: pamu2fcfg gave no mapping for ($user)"} }
            let file = $OWNER_DIR | path join u2f_keys

            if ($file | path exists) {
                let added = $line | str replace $"($user):" ""
                let lines = open --raw $file | lines | where ($it | str trim) != ""

                if ($lines | is-empty) { $"($line)\n" | save --force $file } else {
                    # the owner's keys sit on line 0 whatever login made them (secrets/yubikey maps them to the owners)
                    $lines | enumerate | each {|l| if $l.index == 0 { $"($l.item):($added)" } else { $l.item } }
                    | to text | save --force $file
                }
            } else {
                $"($line)\n" | save $file
            }
        }
        age => {
            heading "age identity, touch without PIN, for sops and the sealed git-crypt key"

            if not (^ykman piv info | str contains "protected by PIN") {
                print "management key: press enter for the default, then give the PIV PIN"
                ^ykman piv access change-management-key -a TDES --protect
            }

            (^age-plugin-yubikey --generate --serial $sn --slot $AGE_SLOT --name lsck0 --pin-policy never
                --touch-policy always) | save --force ($KEY_DIR | path join $"age-($sn).identity")

            yubikey-seal
        }
        _ => { error make {msg: $"yubikey: unknown init step ($step), one of ($INIT_STEPS | str join ' ')"} }
    }
}

# Enrolls the plugged-in key, the given steps or all of pins, pgp, ssh, u2f and age.
export def yubikey-init [...steps: string]: nothing -> nothing {
    let card = card

    if not $card.present { error make {msg: "yubikey: no YubiKey detected"} }
    if not $card.ccid { error make {msg: "yubikey: pcscd refuses this session, enroll from a local login"} }
    if not (secret-is-plaintext $WITNESS) { error make {msg: "yubikey: secrets are locked, unlock them first"} }

    let unknown = $steps | where $it not-in $INIT_STEPS
    if ($unknown | is-not-empty) { error make {msg: $"yubikey: no init step ($unknown | str join ' '), only ($INIT_STEPS | str join ' ')"} }

    let sn = $card.serial
    for step in (if ($steps | is-empty) { $INIT_STEPS } else { $steps }) { init-step $step $sn }

    let identity = $KEY_DIR | path join $"age-($sn).identity"
    let r = if ($identity | path exists) { recipient $identity } else { "" }

    heading $"done: commit configs/base/yubikey; homelab .sops.yaml needs ($r)"
}

# Without a YubiKey (WSL): gh credentials, else the account's ssh key; never an https prompt.
def secrets-pull-with-account []: nothing -> nothing {
    assert equal ($REPO | path join ($SECRETS_PULL | last)) $SECRETS "secrets-pull-with-account: pulls another submodule"
    let pull = {|config: list<string>|
        (do { with-env {GIT_TERMINAL_PROMPT: "0"} { ^git -C $REPO ...$config ...$SECRETS_PULL } }
            | complete).exit_code == 0
    }

    let gh = (which gh | is-not-empty) and ((do { ^gh auth status } | complete).exit_code == 0)
    if $gh and (do $pull [-c "credential.helper=" -c "credential.helper=!gh auth git-credential"]) { return }

    let ssh = "ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new"
    if not (do $pull [-c $"core.sshCommand=($ssh)" -c $GITHUB_OVER_SSH]) {
        error make {msg: ("yubikey: cannot fetch the private secrets submodule: log in with `gh auth login`, or add an "
            + "ssh key with access to github.com/lsck0/secrets, then rerun")}
    }
}

def unlock-identity [identity: path]: nothing -> nothing {
    if not ($identity | path exists) { error make {msg: $"yubikey: no identity file '($identity)'"} }
    if not ($SEALED_KEY | path exists) { error make {msg: $"yubikey: no sealed key ($SEALED_KEY)"} }
    if not (secrets-pulled) { secrets-pull-with-account }
    if not (secrets-pulled) { error make {msg: "yubikey: the pull left configs/secrets empty"} }

    if (secret-is-plaintext $WITNESS) {
        print "yubikey: secrets already unlocked"
        return
    }

    with-key-file {|key|
        if (do { ^age -d -i $identity -o $key $SEALED_KEY } | complete).exit_code != 0 {
            error make {msg: $"yubikey: ($identity) does not open ($SEALED_KEY)"}
        }

        if not (crypt-unlock $key) { error make {msg: "yubikey: git-crypt unlock failed"} }
    }
    if not (secret-is-plaintext $WITNESS) { error make {msg: "yubikey: unlocked, yet the secrets still read as locked"} }
}

# Unlocks configs/secrets/ with a yubikey touch (gpg when no key is present), or with the age identity --identity.
export def yubikey-unlock [--identity: path]: nothing -> nothing {
    if (unwanted) { return }
    if $identity != null { return (unlock-identity $identity) }

    let pulled = secrets-pulled
    # every dot apply comes through here: unlocked, there is nothing to ask the key
    if $pulled and (secret-is-plaintext $WITNESS) { return }

    let card = card
    if not $card.present {
        if (which lsusb | is-not-empty) and (do { ^lsusb -d 1050: } | complete).exit_code == 0 {
            print "yubikey: plugged in but ykman can not reach it, check pcscd and its polkit rule"
        }

        if $pulled and not (secret-is-plaintext $WITNESS) {
            if not (crypt-unlock) { print "yubikey: no key present and pgp git-crypt unlock failed" }
        } else {
            print "yubikey: none plugged in, secrets stay as they are"
        }

        return
    }

    assert ($card.serial != "") "yubikey-unlock: a present key without a serial number"
    let sn = $card.serial
    let stub = $KEY_DIR | path join $"ssh-($sn)"
    let identity = $KEY_DIR | path join $"age-($sn).identity"

    if not ([$stub $identity $SEALED_KEY] | all { path exists }) {
        print $"yubikey: ($sn) is not enrolled \(dot secrets init\), skipping"
        return
    }

    # without a terminal nobody sees the touch cue, and the wait would hold the run for TOUCH_WAIT
    if ($env.DOTFILES_UNATTENDED? | is-not-empty) {
        print "yubikey: no terminal for the touch cue, secrets stay locked: dot secrets unlock"
        return
    }

    if not $pulled {
        with-key-file {|key_file|
            ^install -m600 $stub $key_file

            if not (stub-decrypt $key_file) {
                print "yubikey: the ssh stub stays locked without its passphrase, secrets are not pulled"
                return
            }

            print ">>> touch the YubiKey to pull the secrets (the clone takes a while after the touch)"
            let ssh = $"ssh -i ($key_file) -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
            let pull = [git -C $REPO -c $"core.sshCommand=($ssh)" -c $GITHUB_OVER_SSH ...$SECRETS_PULL]
            if not (with-touch $pull) { print "yubikey: pull failed or no touch" }
        }

        if not (secrets-pulled) { return }
    }

    if (secret-is-plaintext $WITNESS) { return }

    if not $card.ccid {
        print "yubikey: pcscd refuses this session, secrets stay locked; unlock from a local login: dot secrets unlock"
        return
    }

    print ">>> touch the YubiKey to unlock the secrets"
    with-key-file {|key|
        if not (with-touch [age -d -i $identity -o $key $SEALED_KEY]) {
            print "yubikey: unlock failed or no touch"
        } else if not (crypt-unlock $key) {
            print "yubikey: git-crypt unlock failed"
        }
    }
}

export def yubikey-lock []: nothing -> nothing {
    if (unwanted) { return }
    # git would climb from the empty submodule dir into this repo
    if not (secrets-pulled) { error make {msg: "yubikey: configs/secrets is not pulled, there is nothing to lock"} }
    ^git -C $SECRETS crypt lock
    if (secret-is-plaintext $WITNESS) { error make {msg: "yubikey: git-crypt left the secrets in plaintext"} }
}
