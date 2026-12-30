#!/usr/bin/env -S nu --no-config-file
# amdgpu syncs same-timing outputs; switched together one stays dark on wake. One at a time, first off last, on first.

use std/assert

const OUTPUT_SETTLE = 200ms
const IPC_TIMEOUT = "3s"
# the last call's token, never a lock: a hung off could then keep the screens dark
const LATEST = "dpms.latest"

def latest-file []: nothing -> path {
    assert ($LATEST !~ "/") $"dpms: ($LATEST) is a path of its own"
    assert ($env.XDG_RUNTIME_DIR? | default "" | str starts-with "/") "dpms: no runtime dir to leave a token in"
    $env.XDG_RUNTIME_DIR | path join $LATEST
}

# Whether another call came after token's; a file that cannot be read stops nobody.
def superseded [token: string]: nothing -> bool {
    assert ($token != "") "dpms: a call without a token stops at once"
    assert ($token !~ '\s') "dpms: a token save or open could trim differs from itself"
    (try { open --raw (latest-file) } catch { $token }) not-in [$token ""]
}

def main [mode: string]: nothing -> nothing {
    if $mode not-in [on off] { error make {msg: $"dpms: mode is on or off, not ($mode)"} }
    let token = random uuid
    try { $token | save --force (latest-file) } catch {|e| print --stderr $"dpms: ($e.msg)" }
    let names = ^hyprctl monitors all -j | from json | where not disabled | get name
    let order = if $mode == off { $names | reverse } else { $names }
    assert equal ($order | sort) ($names | sort) $"dpms: an output would keep its state: ($names) against ($order)"

    for name in $order {
        # input during an off: its on has the outputs now
        if (superseded $token) { return }
        ^hyprctl dispatch $"hl.dsp.dpms\({ mode = '($mode)', monitor = '($name)' }\)" | ignore
        sleep $OUTPUT_SETTLE
    }

    if (superseded $token) { return }
    # the lock screen stops animating and spawning helpers behind dark screens; the shell may be down
    ^timeout $IPC_TIMEOUT quickshell ipc -p ($nu.home-dir | path join .config quickshell) call lock screens $mode | complete | ignore
}
