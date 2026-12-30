#!/usr/bin/env -S nu --no-config-file
use std/assert
use ../lib/state.nu [save-atomic]
use lib.nu [DOT status-record status-print notify notify-failed state-file state-check toggle-log-err]
use ../../configs/core/wallust/scripts/wallpaper-list.nu [wallpaper-resolve]
use ../../configs/core/wallust/scripts/wallpaper.nu [wallpaper-get theme-get]
use ../../configs/core/wallust/scripts/palette.nu [hex-to-rgb is-light wal-colors-file palette-load]

const THEMES = path self ../../themes
const LAST_FLIP = "theme-mode.nuon"
const MODES = [dark light]
const HEX_COLOR = '^#[0-9a-fA-F]{6}$'

def mode-of [hex: string]: nothing -> string {
    assert ($hex =~ $HEX_COLOR) $"mode-of: ($hex) is no colour"
    if ($hex | hex-to-rgb | is-light) { "light" } else { "dark" }
}

def themes []: nothing -> table {
    let themes = glob ($THEMES | path join "*.json") | each {|file|
        let spec = open $file
        {
            name: ($file | path parse | get stem)
            wallpaper: $spec.wallpaper
            pair: $spec.pair
            background: $spec.special.background
            mode: (mode-of $spec.special.background)
        }
    }

    let modes = $themes | select name mode | transpose --as-record --header-row
    assert ($themes.name | all { "." not-in $in }) "themes: dot theme reads a name with an extension as a wallpaper"
    assert ($themes | is-not-empty) $"themes: none in ($THEMES)"
    assert ($themes | all { $in.pair in $themes.name }) $"themes: one pairs with a theme that is gone"
    assert ($themes | all {|t| ($modes | get $t.pair) != $t.mode }) "themes: a pair of one mode, toggling would not change it"
    assert ($themes | all { ($in.wallpaper | path basename) == $in.wallpaper }) "themes: a wallpaper is a name, resolved in every wallpaper dir"
    assert (($modes | values | uniq | sort) == $MODES) "themes: one mode has no theme to go to"
    $themes
}

def palette []: nothing -> record {
    let palette = palette-load
    if $palette == null { error make {msg: $"no palette in (wal-colors-file), run dot theme first"} }
    assert ($palette.light in ["0" "1"]) $"palette: light is ($palette.light), read as dark"
    assert ($palette.bg =~ $HEX_COLOR) $"palette: the background is ($palette.bg)"
    $palette
}

def current-mode []: nothing -> string { if (palette).light == "1" { "light" } else { "dark" } }

def distance [a: string, b: string]: nothing -> float {
    let from = $a | hex-to-rgb
    let to = $b | hex-to-rgb
    assert (($from | length) == ($to | length)) $"distance: ($a) and ($b) are compared in part"
    let sum = $from | zip $to | each { ($in.0 - $in.1) ** 2 } | math sum
    assert ($sum <= ($from | length)) $"distance: ($a) to ($b) is ($sum), a channel is not in 0 to 1"
    $sum
}

# The theme in effect, for a derived palette the theme of its mode with the nearest background.
def current-theme [themes: table, palette: string]: nothing -> record {
    let named = $themes | where name == $palette | get --optional 0
    if $named != null { return $named }

    let bg = (palette).bg
    let candidates = $themes | where mode == (mode-of $bg)
    assert ($candidates | is-not-empty) $"current-theme: no theme is as light as ($bg)"
    let nearest = $candidates | sort-by { distance $in.background $bg } | first
    assert ($nearest.background =~ $HEX_COLOR) $"current-theme: ($nearest.name) has the background ($nearest.background)"
    $nearest
}

# The last flip, null before the first: {from, palette, to}, what it left and the wallpaper it went to; since a press can
# come before it is through also theme and mode, what it goes to, and settled, whether it got there.
def last-flip []: nothing -> any {
    let last = try { open (state-file $LAST_FLIP) }
    if $last == null { return null }
    assert ($last | describe | str starts-with record) $"last-flip: ($LAST_FLIP) holds no flip"
    assert ([$last.from? $last.to?] | all { $in != null }) $"last-flip: a flip from or to nowhere: ($last | to nuon)"
    $last
}

# The mode and palette in effect, or those the switch under way goes to: it links its wallpaper long before its colours.
def aimed []: nothing -> record<mode: string, palette: string> {
    let last = last-flip
    let mode = current-mode
    assert ($mode in $MODES) $"aimed: the palette is ($mode)"
    if $last.settled? == false and $last.to == (wallpaper-get) and $last.mode != $mode {
        assert ($last.mode in $MODES) $"aimed: a flip to ($last.mode)"
        return {mode: $last.mode, palette: $last.theme}
    }
    {mode: $mode, palette: (theme-get)}
}

def target []: nothing -> record {
    let themes = themes
    let from = wallpaper-get
    assert ($LAST_FLIP | str ends-with ".nuon") $"target: open would hand back ($LAST_FLIP) as text"
    assert (($MODES | length) == 2) $"target: the other mode is one of ($MODES | str join ', ')"
    let now = aimed
    let mode = $MODES | where $it != $now.mode | first
    let palette = $now.palette
    let last = last-flip

    if $last != null and $last.to == $from and $last.palette? != null and ($last.from | path exists) {
        let theme = if $last.palette in $themes.name { $last.palette } else { "" }
        return {mode: $mode, theme: $theme, wallpaper: $last.from, from: $from, palette: $palette}
    }

    let current = current-theme $themes $palette
    let partner = $themes | where name == $current.pair | get --optional 0
    if $partner == null { error make {msg: $"($current.name) pairs with ($current.pair), which is no theme"} }
    let wallpaper = wallpaper-resolve $partner.wallpaper
    if $wallpaper == null { error make {msg: $"($partner.name): wallpaper ($partner.wallpaper) not found, secrets locked?"} }
    assert ($partner.name != $current.name) $"target: ($current.name) is its own pair"
    assert ($partner.mode != $current.mode) $"target: ($partner.name) is ($partner.mode) like ($current.name)"
    assert ($wallpaper | str starts-with "/") $"target: ($wallpaper) is resolved against wherever the press came from"
    {mode: $partner.mode, theme: $partner.name, wallpaper: $wallpaper, from: $from, palette: $palette}
}

def flip []: nothing -> nothing {
    assert ($DOT | path exists) $"flip: ($DOT) moved"
    try {
        let to = target
        assert ($to.mode in $MODES) $"flip: to ($to.mode)"
        assert ($to.wallpaper != "") $"flip: ($to.theme) without a wallpaper, dot theme would pick one"
        let file = state-file $LAST_FLIP
        let before = try { open --raw $file }
        let flip = {from: $to.from, palette: $to.palette, to: ($to.wallpaper | path expand), theme: $to.theme, mode: $to.mode}
        assert ($flip.to | str starts-with "/") $"flip: arrival at ($flip.to) could never be seen"
        let underway = $flip | insert settled false | to nuon

        # before the switch: a press that comes while it runs has to find its way back
        $underway | save-atomic $file
        let failure = try {
            ^nu --no-config-file $DOT theme --sync (if $to.theme != "" { $to.theme } else { $to.wallpaper })
            null
        } catch {|err| $err.msg }

        let arrived = (wallpaper-get) == $flip.to
        # a later press left a record of its own, which stands
        if (open --raw $file) == $underway {
            if $arrived { $flip | insert settled true | to nuon | save-atomic $file } else if $before == null { rm $file } else {
                $before | save-atomic $file
            }
        }
        if $failure != null { error make {msg: $failure} }
        if not $arrived {
            # a newer switch replaced this one and reports for itself: only the bar's ping goes out
            with-env {TOGGLES_QUIET: "1"} { notify "Theme" "Replaced by a newer switch" }
            return
        }

        notify "Theme" $"($to.mode | str capitalize)(if $to.theme != '' { $': ($to.theme)' })"
    } catch {|err|
        notify-failed Theme $err.msg
        toggle-log-err $err.msg
        exit 1
    }
}

def "main get" [--json] {
    assert ($MODES.0 == dark) $"get: the bar shows ($MODES.0) as off"
    let status = try {
        let mode = current-mode
        status-record Theme $mode --text ($mode | str capitalize) --states $MODES
    } catch { status-record Theme error }
    status-print $status $json
}

# what toggle would switch to, without switching
def "main target" [] {
    let to = target
    assert ($to.wallpaper != $to.from or $to.theme != "") "main target: a toggle would stay where it is"
    $to | to json --raw
}

def "main set" [mode: string] {
    state-check "theme mode" $mode $MODES
    if $mode != (try { (aimed).mode }) { flip }
}

def "main light" [] {
    assert ("light" in $MODES) "main light: the mode is gone, its verb is not"
    main set light
}

def "main dark" [] {
    assert ("dark" in $MODES) "main dark: the mode is gone, its verb is not"
    main set dark
}
def "main toggle" [] { flip }

# Theme: get [--json] (dark or light), set <mode> or the mode alone, target (toggle's pick), toggle (bare call).
def main [] { main toggle }
