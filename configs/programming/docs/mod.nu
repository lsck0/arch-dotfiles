use std/assert
use module.nu *

export const meta = {packages: {pacman: [curl fzf kiwix-tools less poppler ripgrep rsync xdg-utils]}}

# docs.nu's collections; ieee is none of them: its terms forbid automated downloads, `docs add` files those by hand
const COLLECTIONS = [rfc specs nist devdocs]

export const options = {
    sync_age_days: {type: int, default: 30, doc: "Age past which a local docs collection is synced again", label: "Sync age (days)", min: 1}
    collections: {
        type: list<string>
        default: $COLLECTIONS
        doc: "Docs kept offline: RFCs, specs (CPUs, languages, graphics, protocols), NIST FIPS and SP, DevDocs; about 2 GB"
        label: "Collections"
        choices: $COLLECTIONS
    }
}

export def link [cfg: record] {
    assert ($cfg.sync_age_days > 0) $"docs: an age of ($cfg.sync_age_days) days syncs on every check"
    assert (open --raw services/docs-sync.service | str contains "/bin/docs sync ") "docs: the unit does not run the command linked beside it"

    let values = {AGE_DAYS: $cfg.sync_age_days, COLLECTIONS: ($cfg.collections | str join " ")}
    [
        (link-commands scripts/docs.nu scripts/rfc.nu)
        # checked daily, synced once due: a day on battery or away only moves it to the next one
        (if ($cfg.collections | is-not-empty) {
            (unit-timer docs-sync.timer "Check daily whether the local docs are due" --service --calendar daily --delay 1h
                --enable --now --values $values)
        })
    ]
}
