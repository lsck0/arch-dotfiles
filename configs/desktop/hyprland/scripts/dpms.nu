#!/usr/bin/env -S nu --no-config-file
# amdgpu syncs same-timing outputs; switched together one stays dark on wake. One at a time, first off last, on first.

use std/assert

const OUTPUT_SETTLE = 200ms
const IPC_TIMEOUT = "3s"

def main [mode: string]: nothing -> nothing {
    if $mode not-in [on off] { error make {msg: $"dpms: mode is on or off, not ($mode)"} }
    let names = ^hyprctl monitors all -j | from json | where not disabled | get name
    let order = if $mode == off { $names | reverse } else { $names }
    assert equal ($order | sort) ($names | sort) $"dpms: an output would keep its state: ($names) against ($order)"

    for name in $order {
        ^hyprctl dispatch $"hl.dsp.dpms\({ mode = '($mode)', monitor = '($name)' }\)" | ignore
        sleep $OUTPUT_SETTLE
    }

    # the lock screen stops animating and spawning helpers behind dark screens; the shell may be down
    ^timeout $IPC_TIMEOUT quickshell ipc -p ($nu.home-dir | path join .config quickshell) call lock screens $mode | complete | ignore
}
