#!/usr/bin/env -S nu --no-config-file
# config/mods/wallust-look builds a Claude Desktop look from each theme's palette: every one must be a look Desktop paints

use std/assert

const HERE = path self .

def main [] {
    let mod = $HERE | path join config mods wallust-look hooks register.ts
    let check = $HERE | path join test look-paints.mjs
    let themes = $HERE | path join .. .. .. themes
    # look-paints.mjs passes over a theme without a palette
    let palettes = glob ($themes | path join "*.json") | where {|file| open $file | get --optional special | is-not-empty }
    assert ($palettes | is-not-empty) $"look: no palette in ($themes), nothing would be checked"
    assert ($mod | path exists) $"look: no mod at ($mod)"
    ^node --experimental-strip-types --no-warnings $check $mod $themes
}
