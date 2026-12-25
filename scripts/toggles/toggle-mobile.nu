#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [switch-run radio-switch]

# Mobile: get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    let switch = radio-switch Mobile wwan
    assert ("available" in $switch) "mobile: a machine without a modem would show it"
    assert ("missing" not-in $switch) "mobile: its on names the missing modem itself, from the hardware's answer"
    switch-run $switch $action --json=$json
}
