#!/usr/bin/env -S nu --no-config-file
# Discord's theme follows the glass toggle: one translucent layer with see-through panes over it, or all opaque.

use std/assert
use checks.nu [check checks-exit]
use mod.nu [theme]

const MODULE = path self .
const PALETTE = path self ../../../themes/gruvbox-dark.json
const LOOK = {deps: {"desktop/hyprland": {blur: true, blur_menus: true, glass_opacity: 0.0}}}

# The layer's and the panes' alpha in the theme rendered under the toggle's state.
def alphas [root: path, state: string]: nothing -> list<float> {
    assert ($state in [glass solid]) $"alphas: the toggle knows no ($state)"
    ^mkdir -p ($root | path join state toggles) ($root | path join cache wal)
    $state | save --force ($root | path join state toggles glass)
    cp $PALETTE ($root | path join cache wal colors.json)
    cd $MODULE
    let css = with-env {XDG_STATE_HOME: ($root | path join state), XDG_CACHE_HOME: ($root | path join cache)} { theme $LOOK "" } | get content
    let values = $css | parse --regex '(?m)^\s*--(?:glass|pane): (?<alpha>[\d.]+);$' | get alpha | into float
    assert (($values | length) == 2) $"alphas: ($values | length) alphas in the theme, wants the layer's and the panes'"
    $values
}

def main []: nothing -> nothing {
    let root = ^mktemp -d | str trim
    assert ($root | str starts-with "/") $"no scratch dir: ($root)"
    let glass = alphas $root glass
    let solid = alphas $root solid
    let again = alphas $root glass
    assert ($glass != $solid) "the theme ignores the toggle"
    ^rm -rf $root
    checks-exit discord [
        (check "glass shows what is behind the layer" true ($glass.0 > 0.5 and $glass.0 < 1))
        (check "no pane adds to the glass" 0.0 $glass.1)
        (check "solid is opaque" [1.0 1.0] $solid)
        (check "back to glass" $glass $again)
    ]
}
