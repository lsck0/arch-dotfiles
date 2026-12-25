#!/usr/bin/env -S nu --no-config-file
# The first login after a reinstall: restores the Proton sign-ins before any app starts, once the keyring is open.

const HERE = path self | path expand | path dirname
const REPO = path self | path expand | path dirname --num-levels 6
use ($HERE | path join sessions.nu) [sessions-archives sessions-restore sessions-settle]
use ($REPO | path join scripts lib secrets.nu) [secret-is-plaintext OWNER_WITNESS]
use std/assert

def main [] {
    assert ($OWNER_WITNESS | str starts-with configs/secrets/) $"proton-sessions: ($OWNER_WITNESS) is readable while the secrets are locked"
    if not (secret-is-plaintext ($REPO | path join $OWNER_WITNESS)) {
        print "dotfiles secrets locked: dot apply core/proton/sessions restores once they are unlocked"
        return
    }

    let statuses = sessions-restore (sessions-archives $REPO)
    assert ($statuses | is-not-empty) "proton-sessions: no app is known, the restore would settle as done"
    $statuses | where status != none | each {|row| print $"($row.app): ($row.status)" } | ignore
    sessions-settle $statuses
}
