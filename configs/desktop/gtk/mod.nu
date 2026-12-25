use module.nu *
use std/assert
use ../../core/wallust/scripts/font.nu [font-load]
use ../../core/wallust/scripts/palette.nu [ICON_THEMES RADIUS_PX hex-rgb255 hex-to-rgb rgb-to-hsv]
use ../cursor/mod.nu [cursor-name cursor-size]
use ../oomox/mod.nu [INTERFACE]

export const meta = {
    deps: [desktop/cursor desktop/oomox]
    reads: [desktop/hyprland]
    packages: {pacman: [breeze-icons gtk-engine-murrine gtk3 gtk4 nwg-look xdg-user-dirs-gtk]}
}

export const options = {
    # no buttons on either side of a client-side title bar: Hyprland closes and moves windows
    button_layout: {
        type: string
        default: ":"
        doc: "Client-side title bar buttons, gnome's button-layout form (left:right, e.g. close,minimize:)"
        label: "Title bar buttons"
        scope: user
        pattern: '^[a-z,]*:[a-z,]*$'
    }
}

const GTK_THEME = "oomox-colors-oomox"
# kde tints breeze's folders to the scheme's accent at load, gtk draws breeze's stock blue: gtk reads a child theme of
# breeze holding only its folder icons in the palette's accent (c4, kdeglobals' AccentColor), kde keeps breeze itself
const ICON_TINT = path self scripts/icon-tint.sh
const ICON_TINT_SUFFIX = "-wal"
const ICONS_SYSTEM = "/usr/share/icons"
# every flatpak reads the host's theme: oomox lives in ~/.themes, settings.ini and the gtk4 gtk.css in the config dir
const FLATPAK_GLOBAL = "[Context]\nfilesystems=~/.themes:ro;xdg-config/gtk-3.0:ro;xdg-config/gtk-4.0:ro;xdg-data/icons:ro;\n"
const WM_PREFERENCES = "org.gnome.desktop.wm.preferences"
# libadwaita offers only named accents: their hues in turns, slate for a grey accent below this saturation
const GNOME_ACCENTS = {blue: 0.592, teal: 0.525, green: 0.364, yellow: 0.114, orange: 0.064, red: 0.981, pink: 0.919, purple: 0.792}
const GNOME_SLATE_SATURATION = 0.25

# The named libadwaita accent nearest the palette's accent (c4, kdeglobals' AccentColor too).
def gnome-accent [hex: string]: nothing -> string {
    # hues are turns: the distance below wraps at 1
    assert ($GNOME_ACCENTS | values | all {|hue| $hue >= 0.0 and $hue < 1.0 }) "gnome-accent: a hue past one turn"
    let hsv = $hex | hex-to-rgb | rgb-to-hsv
    assert ($hsv.0 >= 0.0 and $hsv.0 <= 1.0) $"gnome-accent: ($hex) has hue ($hsv.0), not in turns"
    if $hsv.1 < $GNOME_SLATE_SATURATION { return "slate" }

    $GNOME_ACCENTS | transpose name hue
    | each {|a| let d = ($a.hue - $hsv.0 | math abs); {name: $a.name, distance: ([$d (1 - $d)] | math min)} }
    | sort-by distance | first | get name
}

export def link [cfg: record] {
    if (which flatpak | is-not-empty) { file-text (xdg data flatpak overrides global) $FLATPAK_GLOBAL }
}

export def theme [cfg: record, wallpaper: string] {
    let font = font-load
    let css = file-render config/gtk.css (xdg config gtk-3.0 gtk.css) {FONT: $font.family} --generated

    # libadwaita ignores gtk-theme-name, so its gtk.css imports oomox's export; gtk expands no ~ in url()
    let theme_css = $nu.home-dir | path join .themes $GTK_THEME gtk-4.0 gtk.css
    let css4 = file-render config/gtk4.css (xdg config gtk-4.0 gtk.css) {THEME_CSS: $theme_css, RADIUS_PX: $RADIUS_PX} --generated

    assert ($css.content !~ '@[A-Z_]+@') "gtk: a placeholder of gtk.css no value fills"
    assert ($css4.content !~ '@[A-Z_]+@') "gtk: a placeholder of gtk4.css no value fills"

    let p = palette-load
    if $p == null { return [$css $css4] }

    let mono = $"($font.mono) ($font.ui_size)"
    let ui = $"($font.family) ($font.ui_size)"
    let light = $p.light == "1"
    let scheme = if $light { "prefer-light" } else { "prefer-dark" }
    let breeze = if $light { $ICON_THEMES.light } else { $ICON_THEMES.dark }
    let icons = $"($breeze)($ICON_TINT_SUFFIX)"
    let tint_dir = xdg data icons $icons
    # a user theme under breeze's own name would shadow it for kde too, and the undo removes it
    assert ($icons not-in ($ICON_THEMES | values)) $"gtk: the tinted icons would shadow ($breeze)"
    assert ($ICON_THEMES.light != $ICON_THEMES.dark) "gtk: light and dark would build one icon theme in turns"

    # rebuilt when the accent, the breeze package or the script changes; the settings below name it
    # the variant too: a light/dark flip that keeps c4 would otherwise find the other variant's key recorded
    let tint_key = [$breeze $p.c4 (package-version breeze-icons | default "") (open --raw $ICON_TINT | hash sha256)] | str join ":"

    let cursor = cursor-name ($cfg.deps?."desktop/cursor"?.active? | default false)
    let size = cursor-size $cfg.deps?."desktop/cursor"?

    let ini = [
        "[Settings]" $"gtk-theme-name=($GTK_THEME)" $"gtk-font-name=($ui)" $"gtk-icon-theme-name=($icons)"
        $"gtk-decoration-layout=($cfg.button_layout)" $"gtk-cursor-theme-name=($cursor)"
        $"gtk-cursor-theme-size=($size)"
    ]

    assert ($ini | all { $in !~ '\n' }) $"gtk: a setting broke its line: ($ini | to nuon)"

    # gtk2 under xwayland ignores GDK_SCALE and sees 96 dpi, so only its font can follow the xwayland scale
    let ui2 = $"($font.family) ($font.ui_size * (xwayland-scale-for $cfg))"
    let rc2 = [$"gtk-theme-name=\"($GTK_THEME)\"" $"gtk-icon-theme-name=\"($icons)\"" $"gtk-font-name=\"($ui2)\""
        $"gtk-cursor-theme-name=\"($cursor)\""
    ]

    let set = {|name, key, value| exec $name [gsettings set $INTERFACE $key $value] }

    [
        $css
        $css4
        (exec gtk-icon-tint [$ICON_TINT ($ICONS_SYSTEM | path join $breeze) $tint_dir $p.c4] --key $tint_key --creates $tint_dir
            --undo [rm --recursive --force ...([$ICON_THEMES.light $ICON_THEMES.dark] | each { xdg data icons $"($in)($ICON_TINT_SUFFIX)" })])
        ([gtk-3.0 gtk-4.0] | each {|dir| file-text (xdg config $dir settings.ini) ($ini | to text) --generated })
        (file-text (xdg config gtk-2.0 gtkrc) ($rc2 | to text) --generated)
        (do $set gtk-scheme color-scheme $scheme)
        (do $set gtk-font font-name $ui)
        (do $set gtk-document-font document-font-name $ui)
        (do $set gtk-mono-font monospace-font-name $mono)
        (do $set gtk-accent accent-color (gnome-accent $p.c4))
        (do $set gtk-icons icon-theme $icons)
        (do $set gtk-cursor cursor-theme $cursor)
        (do $set gtk-cursor-size cursor-size ($size | into string))
        (exec gtk-buttons [gsettings set $WM_PREFERENCES button-layout $cfg.button_layout])
        # oomox's export flips it again once the theme files are new, which a running gtk3 app needs to reread them
        (do $set gtk-theme gtk-theme $GTK_THEME)
        (font-manager-style $p $light)
    ]
}

# font-manager keeps its own dark switch, off by default, and paints its preview white whatever the theme says.
def font-manager-style [p: record, light: bool]: nothing -> list<record> {
    assert equal $light ($p.light == "1") "font-manager-style: a light preview under a dark palette"
    let schema = "com.github.FontManager.FontManager"
    if (^gsettings list-schemas | lines | all { $in != $schema }) { return [] }

    let rgb = {|hex| $"rgb\(($hex | hex-rgb255 | str join ',')\)" }
    let set = {|name, key, value| exec $name [gsettings set $schema $key $value] }

    [
        (do $set font-manager-dark prefer-dark-theme (not $light | into string))
        (do $set font-manager-preview-bg preview-background-color (do $rgb $p.bg_conditioned))
        (do $set font-manager-preview-fg preview-foreground-color (do $rgb $p.fg))
    ]
}
