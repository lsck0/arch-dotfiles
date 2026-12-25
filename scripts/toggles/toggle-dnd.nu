#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [switch-run shell-call]

# how the shell's setDnd answers a word it does not know
const REFUSAL = "bad value"

# Do not disturb: get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    switch-run {
        label: "Do not disturb"
        is-on: {|| (shell-call notifications isDnd | str trim) == on }
        on: {||
            let reply = shell-call notifications setDnd "true" | str trim
            assert ($reply != off) "dnd: the shell stayed loud"
            assert (not ($reply | str starts-with $REFUSAL)) $"dnd: the shell took true for no state: ($reply)"
        }
        off: {||
            let reply = shell-call notifications setDnd "false" | str trim
            assert ($reply != on) "dnd: the shell stayed quiet"
            assert (not ($reply | str starts-with $REFUSAL)) $"dnd: the shell took false for no state: ($reply)"
        }
    } $action --json=$json
}
