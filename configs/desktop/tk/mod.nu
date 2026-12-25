use module.nu *
use std/assert
use ../../core/wallust/scripts/editor.nu [editor-roles]
use ../../core/wallust/scripts/palette.nu [hex-to-rgb palette-rgb readable-on rgb-to-hex shade]

# xorg-xrdb merges the resources; tk itself comes with the apps (python's tkinter, maxima, x11 tools)
export const meta = {deps: [core/wallust], reads: [desktop/hyprland], packages: {pacman: [xorg-xrdb]}}

# hyprland_autostart.lua merges every wal/*.Xresources at login: Xwayland starts with an empty resource database
const RESOURCES = "wal/colors-tk.Xresources"
const CONTROL_SHADE = 0.08
const IDLE_THEME = "wallust"

# Tk and the athena widgets (xeyes, xmaxima's) read their colours from the X resource database, nothing else.
def resources [p: record]: nothing -> string {
    let known = $p | columns | sort
    assert equal $known [accent bg dim fg selection] $"tk: other roles than the resources take: ($known | str join ' ')"
    let p = $p | update cells { hex-to-rgb }
    let bg = $p.bg
    let control = $bg | shade $CONTROL_SHADE
    let fg = $p.fg | readable-on $bg

    assert ($control != $bg) "tk: a hovered button looks like the window"

    {
        background: $bg, foreground: $fg
        activeBackground: $control, activeForeground: ($fg | readable-on $control)
        selectBackground: $p.selection, selectForeground: ($fg | readable-on $p.selection)
        troughColor: $control, highlightBackground: $bg, highlightColor: $p.accent
        insertBackground: $fg, selectColor: $p.accent, disabledForeground: $p.dim
    } | items {|key, color| $"*($key): ($color | rgb-to-hex --prefix '#')" } | str join "\n"
}

# IDLE paints its editor and shell from its own highlight theme, not from tk's resources.
def idle-theme [r: record]: nothing -> record {
    let pair = {|name, fg, bg| {$"($name)-foreground": $fg, $"($name)-background": $bg} }
    let pairs = [
        (do $pair normal $r.fg $r.bg) (do $pair keyword $r.keyword $r.bg) (do $pair builtin $r.builtin $r.bg)
        (do $pair comment $r.comment $r.bg) (do $pair string $r.string $r.bg) (do $pair definition $r.function $r.bg)
        (do $pair hilite $r.fg $r.selection) (do $pair hit $r.fg $r.search)
        (do $pair error $r.bg $r.error) (do $pair stdin $r.fg $r.bg) (do $pair stdout $r.info $r.bg)
        (do $pair stderr $r.error $r.bg) (do $pair console $r.comment $r.bg) (do $pair break $r.fg $r.current)
        (do $pair context $r.fg $r.surface) (do $pair linenumber $r.line_number $r.bg)
        {cursor-foreground: $r.fg}
    ]
    let theme = $pairs | reduce {|it, acc| $acc | merge $it }
    assert equal ($theme | columns | length) ($pairs | each { columns | length } | math sum) "tk: IDLE's theme paints one tag twice"
    assert ($theme | values | all { $in =~ '^#[0-9a-fA-F]{6}$' }) $"tk: IDLE takes hex colours only: ($theme)"
    $theme
}

export def theme [cfg: record, wallpaper: string] {
    let p = palette-rgb tk
    if $p == null { return [] }

    let roles = $p | editor-roles $p.bg
    let tk = {bg: $roles.bg, fg: $roles.fg, selection: $roles.selection, dim: $roles.comment, accent: $roles.info}
    # the login merges wal/*.Xresources
    assert ($RESOURCES =~ '^wal/[^/]+\.Xresources$') $"tk: the login never merges ($RESOURCES)"
    let file = xdg cache $RESOURCES
    let then = xrdb-merge-then $file
    let idlerc = xdg config idlerc

    let text = resources $tk
    let odd = $text | lines | where $it !~ '^\*[a-zA-Z]+: #[0-9a-fA-F]{6}$'
    assert ($odd | is-empty) $"tk: xrdb takes these for something else: ($odd)"

    [
        (file-text $file $"($text)\n" --generated --then $then)
        (ini-merge ($idlerc | path join config-highlight.cfg) {$IDLE_THEME: (idle-theme $roles)})
        (ini-merge ($idlerc | path join config-main.cfg) {Theme: {default: "False", name: $IDLE_THEME, name2: ""}})
    ]
}
