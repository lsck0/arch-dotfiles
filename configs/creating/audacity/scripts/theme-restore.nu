#!/usr/bin/env -S nu --no-config-file
# audacity rewrites its whole cfg from memory on exit, GUI/Theme as it started included: puts the palette's back

use std/assert
use ../../../../scripts/lib/ini.nu [ini-rows]
use ../../../../scripts/lib/state.nu [state-dir state-locked xdg]
use ../../../core/wallust/scripts/palette.nu [palette-load]

# audacity's own theme ids
const THEMES = [classic light dark high-contrast]

# The GUI/Theme the palette in effect wants.
export def audacity-theme []: nothing -> string {
    let light = palette-load | get --optional light
    assert ($light in [null "0" "1"]) $"audacity-theme: light is ($light), neither 0 nor 1"
    let theme = if $light == "1" { "light" } else { "dark" }
    assert ($theme in $THEMES) $"audacity-theme: audacity ships no theme ($theme)"
    $theme
}

# Under the lock dot's own ini merges take; a value already in place writes nothing, so the watch does not loop.
def main []: nothing -> nothing {
    let cfg = xdg config audacity audacity.cfg
    if not ($cfg | path exists) { return }
    let theme = audacity-theme
    let edits = [{values: {GUI: {Theme: $theme}}, missing_only: false}]
    let before = open --raw $cfg | lines | length
    state-locked $"(state-dir)/json.lock" ini-update {file: $cfg, edits: $edits} | ignore

    assert ((open --raw $cfg | lines | length) >= $before) $"audacity: ($cfg) lost settings to the merge"
    let written = ini-rows (open --raw $cfg) | where section == GUI and key == Theme | get value
    assert equal $written [$theme] $"audacity: ($cfg) does not name one theme, the palette's"
}
