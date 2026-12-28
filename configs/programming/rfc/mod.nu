use std/assert
use module.nu *

export const meta = {packages: {pacman: [fzf less rsync]}}

export const options = {
    sync_age_days: {type: int, default: 30, doc: "Age past which the local RFC mirror is synced again", label: "Sync age (days)", min: 1}
}

export def link [cfg: record] {
    assert ($cfg.sync_age_days > 0) $"rfc: an age of ($cfg.sync_age_days) days syncs on every check"
    assert (open --raw services/rfc-sync.service | str contains "/bin/rfc sync ") "rfc: the unit does not run the command linked beside it"

    [
        (link-commands scripts/rfc.nu)
        # checked daily, synced once due: a day on battery or away only moves it to the next one
        (unit-timer rfc-sync.timer "Check daily whether the RFC mirror is due" --service --calendar daily --delay 1h --enable --now
            --values {AGE_DAYS: $cfg.sync_age_days})
    ]
}
