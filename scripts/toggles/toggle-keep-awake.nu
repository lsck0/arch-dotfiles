#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [switch-run unit-active failure-raise]

const UNIT = "toggle-keep-awake.service"
const INHIBIT = [systemd-inhibit --what=sleep:idle --who=toggles "--why=keep-awake toggle enabled" --mode=block sleep infinity]

# Keep awake: get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    assert (($INHIBIT | last) == infinity) $"keep-awake: the lock ends by itself after ($INHIBIT | last)"
    assert ("--mode=block" in $INHIBIT) "keep-awake: a delay lock only puts the sleep off for seconds"

    switch-run {
        label: "Keep awake"
        is-on: {|| unit-active $UNIT --user }
        on: {|| ^systemd-run --user --quiet --collect $"--unit=($UNIT)" ...$INHIBIT | complete | failure-raise systemd-run }
        off: {|| ^systemctl --user stop $UNIT | complete | failure-raise systemctl }
    } $action --json=$json
}
