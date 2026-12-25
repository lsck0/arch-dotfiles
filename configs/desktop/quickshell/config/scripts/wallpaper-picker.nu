#!/usr/bin/env -S nu --no-config-file
# without quickshell a bemenu picker: the keybind runs this without a terminal, where dot's fzf picker cannot draw

const HERE = path self | path expand | path dirname
use std/assert
use ($HERE | path join lib shell.nu) [shell-call xdg-path]

const MENU = ($HERE | path join .. .. .. hyprland scripts picker.nu | path expand)
const THEME_LIST = ($HERE | path join .. plugins image-picker list.nu | path expand)
const WALLPAPER_LIST = ($HERE | path join .. .. .. .. core wallust scripts wallpaper-list.nu | path expand)
const THEME_DIR = ($HERE | path join .. .. .. .. .. themes | path expand)
const DERIVED = "pywal"

def dot-bin []: nothing -> path { $nu.home-dir | path join .local bin dot }

# {label, image} per choice: a theme by name, a wallpaper by file name
def choices-list [themes: bool]: nothing -> table<label: string, image: string> {
    assert (($THEME_DIR | path type) == dir) $"choices-list: no themes in ($THEME_DIR)"
    assert ($THEME_LIST | path exists) $"choices-list: no ($THEME_LIST)"
    assert ($WALLPAPER_LIST | path exists) $"choices-list: no ($WALLPAPER_LIST)"
    if $themes {
        ^$THEME_LIST themes $THEME_DIR $WALLPAPER_LIST | lines | split column "\t" image thumb label | select label image
    } else {
        ^(dot-bin) internal theme list | lines | where $it != "" | each {|f| {label: ($f | path basename), image: $f} }
    }
}

def fallback-pick [themes: bool]: nothing -> nothing {
    assert ($MENU | path exists) $"fallback-pick: no ($MENU)"
    let choices = choices-list $themes
    assert ($choices | all {|c| $c.image | str starts-with "/" }) "fallback-pick: a choice's image is not absolute"
    assert ($choices | all {|c| $c.label != "" }) "fallback-pick: a choice without a label, an empty pick means none"
    let picked = $choices.label | str join "\n" | ^$MENU -p (if $themes { "theme" } else { "wallpaper" }) | complete
    let label = $picked.stdout | str trim

    if $picked.exit_code != 0 or $label == "" { return }

    let image = $choices | where label == $label | get 0?.image
    if $image != null { ^(dot-bin) theme (if $themes { $label } else { $image }) }
}

def main [--themes] {
    let wal = xdg-path cache wal

    # what dot theme recorded as in effect: a theme's name, or DERIVED, under which the Themes tab preselects none
    let recorded = try { open --raw ($wal | path join nvim_theme) | str trim } catch { "" }

    let payload = {
        mode: (if $themes { 1 } else { 0 })
        wallpaper: ($wal | path join wallpaper | path expand)
        theme: (if $recorded == $DERIVED { "" } else { $recorded })
    }

    assert ($payload.wallpaper | str starts-with "/") $"wallpaper-picker: ($payload.wallpaper) is not absolute"
    assert (not ($payload.theme | str contains "/")) $"wallpaper-picker: ($payload.theme) is a path, not a theme's name"
    # summon exits 0 with the reason when no picker opened, so only "ok" means one is open
    let summoned = shell-call shell summon panel.image-picker ($payload | to json -r) | complete

    if ($summoned.stdout | str trim) != "ok" {
        print --stderr "quickshell picker unavailable; falling back to bemenu"
        fallback-pick $themes
    }
}
