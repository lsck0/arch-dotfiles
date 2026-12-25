#!/usr/bin/env -S nu --no-config-file
# One window over every monitor; no_warps while it maps, else focusing it yanks the cursor.

use std/assert
use ../../../../scripts/lib/platform.nu [monitors-live]
use ../../../../scripts/lib/proc.nu [wait-until]
use ../../quickshell/config/scripts/lib/shell.nu [action-notify]

const MAP_WAIT = 3sec
const MAP_POLL = 50ms
const FOCUS_SETTLE = 100ms
const TITLE = "Zoom"
const GLYPH = "\u{f0349}"
# the toggle's own pkill ends a running zoom with SIGTERM, which is no failure
const EXIT_CODE_SIGTERM = -15

def warps-set [value: bool]: nothing -> nothing {
    ^hyprctl eval $"hl.config\({ cursor = { no_warps = ($value) } }\)" | ignore
}

def main [] {
    let existing = ^hyprctl -j clients | from json | where title == "wayland-boomer"

    if ($existing | is-not-empty) {
        ^pkill -x wayland-boomer | ignore
        return
    }

    # every real monitor, not an agent's headless output: grim alone spans those too and renders at its higher scale
    let monitors = monitors-live
    let scale = $monitors | where focused | get --optional 0.scale | default ($monitors | get 0.scale)
    let x = $monitors | get x | math min
    let y = $monitors | get y | math min
    let w = $monitors | each { $in.x + $in.width / $in.scale } | math max | $in - $x | math round
    let h = $monitors | each { $in.y + $in.height / $in.scale } | math max | $in - $y | math round
    let geometry = $"($x),($y) ($w)x($h)"
    # before the pointer option below changes, which only the end of this run sets back
    assert ($scale > 0) $"boomer: a scale of ($scale)"
    assert ($w > 0 and $h > 0) $"boomer: no pixels in ($geometry)"
    assert ($geometry =~ '^-?\d+,-?\d+ \d+x\d+$') $"boomer: grim reads no geometry in ($geometry)"
    assert ($MAP_POLL < $MAP_WAIT) $"boomer: one look at the windows in ($MAP_WAIT)"

    let warps_off = ^hyprctl -j getoption cursor:no_warps | from json | get bool
    warps-set true

    job spawn {
        try {
            ^grim -g $geometry -t ppm - | ^wayland-boomer --monitor-scaling ($scale | into string)
        } catch {|error|
            if $error.exit_code? != $EXIT_CODE_SIGTERM { action-notify $GLYPH $TITLE $"Capture failed: ($error.msg)" }
        }
        "done" | job send 0
    } | ignore

    wait-until $MAP_WAIT $MAP_POLL { ^hyprctl -j clients | from json | any { $in.title == "wayland-boomer" } } | ignore

    sleep $FOCUS_SETTLE
    warps-set $warps_off
    job recv | ignore
}
