use module.nu *
use ../../core/wallust/scripts/palette.nu [palette-rgb condition-bg app-selection shade readable-on is-light rgb-to-hex RADIUS_PX SHADE_CHROME]
use std/assert

export const meta = {packages: {pacman: [themix-gui-git themix-plugin-base16-git xorg-server-xvfb]}}

const EXPORT_DIR = ".config/oomox/export_config"
const EXPORT_CONFIG = "multi_export_oodwaita.json"
const COLORS = "wal/colors-oomox"
# themix-multi-export can hang forever on an oomox gtk-loop bug sigterm cannot reap
const THEMIX_TIMEOUT = [timeout -k 5 20]
export const INTERFACE = "org.gnome.desktop.interface"
const SHADE_TXT = 0.02
const SHADE_BTN = 0.075
const SHADE_HDR_BTN = 0.03
const CARET_SIZE = 0.04
const SPACING_PX = 3

export def link [cfg: record] {
    [
        (files-into ($nu.home-dir | path join $EXPORT_DIR) $"config/($EXPORT_CONFIG)")
        (desktop-override com.github.themix_project.Oomox.desktop { desktop-set {NoDisplay: true} })
    ]
}

export def theme [cfg: record, wallpaper: string] {
    let p = palette-rgb "oomox theme"
    if $p == null { return [] }

    let bg = $p.bg | condition-bg
    let fg = $p.fg
    let selection = $p.c4 | app-selection $fg

    let hex = {|c| $c | rgb-to-hex }
    let on = {|c| $fg | readable-on $c | rgb-to-hex }

    assert ($SHADE_HDR_BTN < $SHADE_BTN) "oomox: a header button stands out more than a button"
    let menu = $bg | shade $SHADE_CHROME
    let txt = $bg | shade $SHADE_TXT
    let btn = $bg | shade $SHADE_BTN
    let hdr_btn = $bg | shade $SHADE_HDR_BTN
    let caret = do $on $txt

    let values = {
        NAME: wal, BG: (do $hex $bg), FG: (do $on $bg), MENU_BG: (do $hex $menu), MENU_FG: (do $on $menu)
        SEL_BG: (do $hex $selection.0), SEL_FG: (do $hex $selection.1), TXT_BG: (do $hex $txt), TXT_FG: (do $on $txt)
        BTN_BG: (do $hex $btn), BTN_FG: (do $on $btn), HDR_BTN_BG: (do $hex $hdr_btn), HDR_BTN_FG: (do $on $hdr_btn)
        CARET1_FG: $caret, CARET2_FG: $caret, CARET_SIZE: $CARET_SIZE
        GTK3_GENERATE_DARK: (if ($bg | is-light) { "False" } else { "True" }), ROUNDNESS: $RADIUS_PX, SPACING: $SPACING_PX, GRADIENT: "0.0"
    }

    let colors = $values | items {|k, v| {key: $k, value: $v} } | where key =~ '_?(BG|FG)$'
    let odd = $colors | where value !~ '^[0-9a-fA-F]{6}$'
    assert ($odd | is-empty) $"oomox: themix takes six hex digits without a #: ($odd)"
    assert equal ($colors | length) 14 "oomox: a colour themix reads is missing"
    let unreadable = [BG MENU_BG SEL_BG TXT_BG BTN_BG HDR_BTN_BG] | where {|k| ($values | get $k) == ($values | get ($k | str replace BG FG)) }
    assert ($unreadable | is-empty) $"oomox: text in its own background's colour: ($unreadable)"

    let text = $values | items {|k, v| $"($k)=($v)" } | str join "\n"

    [(file-text (xdg cache $COLORS) $"($text)\n" --generated --then (then-step themix-export))]
}

# Exports the gtk themes from the wallust colors under Xvfb: on the session's display themix flashes a window.
export def themix-export []: nothing -> nothing {
    # xvfb-run sleeps a fixed 3s for Xvfb to come up; it is listening in well under one
    let argv = $THEMIX_TIMEOUT ++ [xvfb-run -a -w 1 -e /dev/stderr themix-multi-export]

    let out = with-env {GDK_BACKEND: x11, WAYLAND_DISPLAY: null} {
        run-external ...$argv ($nu.home-dir | path join $EXPORT_DIR $EXPORT_CONFIG) (xdg cache $COLORS) o+e>| complete
    }

    if $out.exit_code != 0 {
        error make {msg: $"themix export ($EXPORT_CONFIG) exited ($out.exit_code): ($out.stdout | lines | last 6 | str join ' ')"}
    }

    # running gtk3 apps reread the exported theme only on a theme name change, so it is flipped away and back
    let theme = ^gsettings get $INTERFACE gtk-theme | complete | get stdout | str trim | str trim --char "'"

    if ($theme | is-empty) { return }

    # a failed flip away only leaves running apps on the old export; the flip back must land, or gtk has no theme
    ^gsettings set $INTERFACE gtk-theme "" | complete | ignore
    let back = ^gsettings set $INTERFACE gtk-theme $theme | complete
    if $back.exit_code != 0 { error make {msg: $"gsettings could not set gtk-theme back to ($theme): ($back.stderr | str trim)"} }
}
