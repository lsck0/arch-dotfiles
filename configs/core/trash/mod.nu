use module.nu *
use std/assert

export const meta = {packages: {pacman: [trash-cli]}}

export const options = {
    retention_days: {
        type: int
        default: 1
        doc: "Days trash-empty.timer keeps a deleted file before purging it, trash-empty(1)'s days argument"
        label: "Trash retention (days)"
        min: 0
        scope: user
    }
}

export def link [cfg: record] {
    let unit = open --raw services/trash-empty.service
    assert ($unit =~ ' --trash-dir \S+/Trash @RETENTION_DAYS@\n') "trash: without its days trash-empty purges everything"
    assert ($unit =~ 'trash-empty -f ') "trash: trash-empty would wait for an answer nobody gives"
    [
        (shell-aliases trash)
        (unit-timer trash-empty.timer "Daily user trash cleanup" --service --values {RETENTION_DAYS: $cfg.retention_days}
            --calendar daily --delay 1h --enable --now)
    ]
}
