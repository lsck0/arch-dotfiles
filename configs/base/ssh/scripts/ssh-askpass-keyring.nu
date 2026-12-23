#!/usr/bin/env -S nu --no-config-file
# ssh passphrase from the login keyring, else the secrets copy on a fresh install

const REPO = path self ../../../..
use ($REPO | path join scripts lib secrets.nu) [secret-is-plaintext]

const PASSPHRASE = "configs/secrets/keys/ssh/passphrase"

def main [...prompt: string]: nothing -> nothing {
    # ssh-add asks again without limit, and the answer here never changes
    if ($prompt | str join " ") starts-with "Bad passphrase" { exit 1 }

    # no daemon yet (linger starts ssh-add before login): a lookup would d-bus-activate a bare one ahead of pam's
    let runtime = $env.XDG_RUNTIME_DIR?
    if $runtime != null and ($runtime | path join keyring control | path exists) {
        let keyring = do { ^secret-tool lookup ssh-key ssh_privatekey } | complete
        if $keyring.exit_code == 0 { print --no-newline $keyring.stdout; return }
    }

    let file = $REPO | path join $PASSPHRASE
    if not (secret-is-plaintext $file) { exit 1 }

    print (open --raw $file | lines | get --optional 0 | default "")
}
