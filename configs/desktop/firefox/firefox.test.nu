#!/usr/bin/env -S nu --no-config-file
# Every theme through pywalfox's derivation: text holds 4.5:1, the highlight 3:1; extensions_off match force_installed.

use mod.nu [FORCED_EXTENSIONS pywalfox-slots pywalfox-brighten PYWALFOX_POPUP PYWALFOX_FIELD PYWALFOX_FRAME_LIGHT]
use ../../core/wallust/scripts/palette.nu [hex-to-rgb contrast]

use std/assert

const THEMES = path self ../../../themes
const POLICIES = path self config/policies.json
const TEXT = 4.5
const HIGHLIGHT = 3.0
const WHITE = [1.0 1.0 1.0]

def surfaces [theme: record]: nothing -> list<record> {
    let slots = pywalfox-slots $theme.special.background $theme.special.foreground $theme.colors.color4 $theme.colors.color5
    let c = $theme.colors | merge $slots
    let c0 = $c.color0 | hex-to-rgb
    assert ("color7" in $slots or "color15" in $slots) $"firefox.test: neither a light nor a dark derivation: ($slots | columns)"
    # the light slots set color7, the frame's source; the dark ones leave it
    if "color7" in $slots {
        let text = $c0 | pywalfox-brighten $PYWALFOX_POPUP
        let frame = $c.color7 | hex-to-rgb | pywalfox-brighten $PYWALFOX_FRAME_LIGHT.0 $PYWALFOX_FRAME_LIGHT.1 $PYWALFOX_FRAME_LIGHT.2
        [
            [what a b want];
            ["text on frame" $text $frame $TEXT]
            ["text on toolbar, popup, url bar" $text $WHITE $TEXT]
            ["highlight" $WHITE ($c.color3 | hex-to-rgb) $HIGHLIGHT]
        ]
    } else {
        let text = $c.color15 | hex-to-rgb
        [
            [what a b want];
            ["text on frame" $text $c0 $TEXT]
            ["text on toolbar and popup" $text ($c0 | pywalfox-brighten $PYWALFOX_POPUP) $TEXT]
            ["text on url bar" $text ($c0 | pywalfox-brighten $PYWALFOX_FIELD) $TEXT]
            ["highlight" $c0 ($c.color10 | hex-to-rgb) $HIGHLIGHT]
        ]
    }
}

def main [] {
    # extensions_off picks from FORCED_EXTENSIONS: one missing there cannot be left out, one extra leaves nothing out
    let forced = open $POLICIES | get policies.ExtensionSettings | transpose id spec
        | where spec.installation_mode == force_installed | get id | sort

    if $forced != ($FORCED_EXTENSIONS | sort) {
        error make {msg: $"firefox.test: FORCED_EXTENSIONS differs from policies.json's force_installed ids: ($forced | to nuon)"}
    }

    let themes = glob ($THEMES | path join *.json) | sort
    assert ($themes | is-not-empty) $"firefox.test: no theme in ($THEMES)"
    let failed = $themes | each {|f|
        surfaces (open $f) | where {|s| (contrast $s.a $s.b) < $s.want }
        | each {|s| $"($f | path basename): ($s.what) ((contrast $s.a $s.b) | math round --precision 2):1" }
    } | flatten

    for line in $failed { print --stderr $"firefox.test: ($line)" }
    if ($failed | is-not-empty) { error make {msg: $"firefox.test: ($failed | length) surfaces below their contrast"} }
}
