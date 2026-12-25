#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [switch-run unit-active failure-raise]

const SHOW_TIMEOUT_S = 3
const POWER_TIMEOUT_S = 5

# Bluetooth: get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    # timeout takes 0 as no limit
    assert ($SHOW_TIMEOUT_S > 0) "bluetooth: a probe without a limit hangs the bar's poll"
    assert ($POWER_TIMEOUT_S >= $SHOW_TIMEOUT_S) $"bluetooth: a switch gets ($POWER_TIMEOUT_S) s, less than the ($SHOW_TIMEOUT_S) s to read it"

    switch-run {
        label: Bluetooth
        # bluetoothctl waits forever for a bluetoothd that never started (no adapter), so it runs only with one up
        available: {|| (glob /sys/class/bluetooth/hci* | is-not-empty) and (unit-active bluetooth.service) }
        is-on: {|| (^timeout $SHOW_TIMEOUT_S bluetoothctl show | complete).stdout =~ 'Powered: yes' }
        on: {|| ^rfkill unblock bluetooth | complete; ^timeout $POWER_TIMEOUT_S bluetoothctl power on | complete | failure-raise bluetoothctl }
        off: {|| ^timeout $POWER_TIMEOUT_S bluetoothctl power off | complete | failure-raise bluetoothctl }
    } $action --json=$json
}
