#!/usr/bin/env -S nu --no-config-file

use std/assert
use ../../../core/wallust/scripts/font.nu [font-load]
use ../../../core/wallust/scripts/palette.nu [condition-bg hex-to-rgb palette-rgb readable-on rgb-to-hex]

const DEFAULTS = {bg: "#101010", fg: "#d0d0d0", c4: "#5f87af"}
const LIST_LINES = 15

# bemenu styled from the wallust palette and the theme's font; arguments go to bemenu.
def --wrapped main [...args]: nothing -> nothing {
    let p = palette-rgb picker | default ($DEFAULTS | update cells { hex-to-rgb })
    let font = font-load
    let surface = $p.bg | condition-bg
    let accent_rgb = $p.c4 | readable-on $surface
    let bg = $surface | rgb-to-hex --prefix "#"
    let fg = $p.fg | readable-on $surface | rgb-to-hex --prefix "#"
    let accent = $accent_rgb | rgb-to-hex --prefix "#"
    let highlight_fg = $surface | readable-on $accent_rgb | rgb-to-hex --prefix "#"

    let colors = [$bg $fg $accent $highlight_fg]
    assert ($colors | all { $in =~ '^#[0-9a-fA-F]{6}$' }) $"picker: bemenu refuses one of ($colors)"
    assert ($font.size > 0) $"picker: a list in ($font.size)pt"

    (exec bemenu --ignorecase --list $LIST_LINES
        --fn $"($font.mono) ($font.size)"
        --tb $bg --tf $accent --fb $bg --ff $fg --nb $bg --nf $fg --hb $accent --hf $highlight_fg --scb $bg --scf $accent
        ...$args)
}
