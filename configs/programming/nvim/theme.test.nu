#!/usr/bin/env -S nu --no-config-file
# Every theme names its colorscheme in theme.lua's COLORSCHEMES, wal included: an unnamed one falls back to wal with a
# warning on every start.

use std/assert

const THEME_LUA = path self config/lua/theme.lua
const THEMES = path self ../../../themes

def main [] {
    let source = open --raw $THEME_LUA
    let table = $source | parse --regex '(?s)local COLORSCHEMES = \{(?<body>.*?)\n\}' | get 0.body
    let mapped = $table | parse --regex '\["(?<name>[^"]+)"\] =' | get name
    let themes = glob ($THEMES | path join "*.json") | each { path parse | get stem }
    let missing = $themes | where $it not-in $mapped
    assert ($missing | is-empty) $"themes/ without a COLORSCHEMES entry in theme.lua: ($missing | str join ' ')"
}
