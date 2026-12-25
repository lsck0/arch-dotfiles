use std/assert
use module.nu *

export const options = {
    poster: {
        type: bool
        default: false
        doc: "This machine posts its Claude usage to the TRMNL panel; one poster per panel, a second would overwrite it"
        label: "Post to TRMNL"
    }
    interval_min: {
        type: int
        default: 15
        doc: "Minutes between posts; a divisor of 60, so the steps within each hour are even"
        label: "Post interval (min)"
        choices: [1 2 3 4 5 6 10 12 15 20 30]
    }
}

export def link [cfg: record] {
    if not $cfg.poster or not (secret-is-plaintext (secret-path keys trmnl-claude.env)) { return [] }
    assert (60 mod $cfg.interval_min == 0) $"trmnl-claude: ($cfg.interval_min) min does not divide the hour, one gap would be shorter"
    # it stands unquoted in the unit's Exec lines
    assert ($env.PWD !~ '[\s%]') $"trmnl-claude: systemd would split or expand ($env.PWD)"

    [
        (unit-file services/trmnl-claude.service --values {DIR: $env.PWD})
        (unit-file services/trmnl-claude.timer --values {INTERVAL_MIN: $cfg.interval_min} --enable --now)
    ]
}
