use module.nu *
use scripts/sessions.nu [sessions-archives sessions-backup sessions-restore sessions-settle MARKER NOT_SIGNED_IN]
use std/assert

export const meta = {packages: {pacman: [python-secretstorage sqlite]}, backup: {secrets: true}, volatile: true}

const PASS_DESKTOP = "proton-pass.desktop"

# What the login unit would do, for an apply in a session; once settled only the unit file stays.
export def link [cfg: record] {
    if not (owner-unlocked) { return [] }
    let unit = open --raw services/proton-sessions-restore.service
    assert ($unit | str contains $MARKER) $"proton-sessions: the login unit's condition is not on ($MARKER), it would run at every login"
    let command = "ExecStart=%h/.local/bin/proton-sessions-restore"
    assert ($unit | str contains $command) "proton-sessions: the login unit runs another command than the linked one"
    assert ($unit =~ '(?m)^Before=graphical-session\.target$') "proton-sessions: an app could start before its session is back"
    [
        # pass's cookie store follows the desktop (kwallet under plasma): pinned to one a reinstall carries keyless
        (desktop-exec $PASS_DESKTOP proton-pass --args [--password-store=basic])
        (link-commands scripts/proton-sessions-restore.nu)
        # reenable: a changed WantedBy leaves the old target's wants link behind
        (unit-file services/proton-sessions-restore.service --enable --then [systemctl --user reenable proton-sessions-restore.service])
        (step sessions-restore-now --creates (xdg state $MARKER))
    ]
}

export def sessions-restore-now []: nothing -> nothing {
    let archives = sessions-archives $env.DOTFILES
    assert ($archives | str starts-with $env.DOTFILES) $"proton-sessions: ($archives) is another checkout's"
    let statuses = sessions-restore $archives
    assert equal ($statuses.app | uniq --repeated) [] "proton-sessions: an app restored twice"

    for row in ($statuses | where status in [restored locked waiting]) {
        log-info $"proton-sessions: ($row.app) ($row.status)"
    }

    sessions-settle $statuses
}

export def backup [cfg: record]: nothing -> nothing {
    let archives = sessions-archives $env.DOTFILES
    assert ($archives | str contains /configs/secrets/keys/) $"proton-sessions: ($archives) is not encrypted"
    assert ($NOT_SIGNED_IN != saved) "proton-sessions: an app never signed in to would count as saved"
    assert $meta.backup.secrets "proton-sessions: the backup would run on locked secrets and overwrite the archives"
    for row in (sessions-backup $archives | where status != saved) {
        # an app never signed in to here (Meet, unused) is expected and keeps its archive: in the run file only
        if $row.status == $NOT_SIGNED_IN { log-debug $"proton-sessions: ($row.app): ($row.status)"; continue }
        print --stderr $"proton-sessions: ($row.app): ($row.status)"
    }
}

export def restore [cfg: record] {
    sessions-restore-now
}
