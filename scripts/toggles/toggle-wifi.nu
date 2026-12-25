#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [switch-run radio-switch]

# Wi-Fi: get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    let switch = radio-switch Wi-Fi wifi
    assert ("available" in $switch) "wifi: a machine without an adapter would show it"
    assert ("missing" not-in $switch) "wifi: its on names the missing hardware itself, a blocked adapter would hide that"
    switch-run $switch $action --json=$json
}
