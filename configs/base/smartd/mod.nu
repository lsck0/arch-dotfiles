use std/assert
use module.nu *

export const meta = {packages: {native: [smartmontools]}, volatile: true}

export const options = {
    test_schedule: {
        type: string
        default: "S/../.././02|L/../../6/03"
        doc: "When smartd runs self-tests, smartd.conf(5) -s regex syntax (default: short test daily at 02:00, long test Saturday at 03:00)"
        label: "SMART test schedule"
    }
}

export def system [cfg: record] {
    if not (command-exists smartd) { return [] }
    if (^smartctl --scan | str trim | is-empty) { return (unit-disable smartd.service --now) }

    assert (open --raw config/smartd.conf | str contains "-s (@TEST_SCHEDULE@)") "smartd: smartd.conf runs no self-test"
    # smartd splits its directives at a space, and then refuses the file
    if $cfg.test_schedule !~ '^\S+$' { error make {msg: $"smartd: test_schedule ($cfg.test_schedule | to nuon) is not one word"} }

    [
        (unit-enable smartd.service --now)
        (file-render config/smartd.conf /etc/smartd.conf {TEST_SCHEDULE: $cfg.test_schedule} --then (unit-restart smartd.service))
    ]
}
