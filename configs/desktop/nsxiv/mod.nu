use module.nu *
use std/assert
use ../../core/wallust/scripts/palette.nu [ACCENT2_RATIO hex-to-rgb readable-on rgb-to-hex shade]
use ../../core/wallust/scripts/font.nu [font-load]

export const meta = {deps: [core/trash core/wallust], reads: [desktop/hyprland], packages: {pacman: [nsxiv xorg-xrdb]}}

const RESOURCES = "wal/colors-nsxiv.Xresources"
const BAR_SHADE = 0.075

export def link [cfg: record] {
    # nsxiv looks for exactly this name under its config dir's exec, and runs it as a program
    assert (open --raw scripts/key-handler | str starts-with "#!") "nsxiv: the key handler names no interpreter"
    assert ("xorg-xrdb" in $meta.packages.pacman) "nsxiv: nothing merges its resources"
    file-copy scripts/key-handler (xdg config nsxiv exec key-handler) --mode 755
}

# nsxiv reads only the X server's resources: merged here while Xwayland runs, and at login by hyprland_autostart.lua.
export def theme [cfg: record, wallpaper: string] {
    let p = palette-load
    if $p == null { return [] }

    let font = font-load
    let bg = $p.bg_conditioned | hex-to-rgb
    let bar = $bg | shade $BAR_SHADE
    let fg = $p.fg | hex-to-rgb

    let resources = {
        "window.background": $bg
        "window.foreground": ($fg | readable-on $bg)
        "bar.background": $bar
        "bar.foreground": ($fg | readable-on $bar)
        "mark.foreground": ($p.c4 | hex-to-rgb | readable-on $bg --ratio $ACCENT2_RATIO)
    } | items {|key, color| $"Nsxiv.($key): ($color | rgb-to-hex --prefix '#')" }

    let file = xdg cache $RESOURCES
    # hyprland_autostart.lua merges this pattern at login
    assert ($RESOURCES =~ '^wal/colors-[^/]+\.Xresources$') $"nsxiv: no login merges ($RESOURCES)"
    assert ($resources | all { $in =~ '^Nsxiv\.\w+\.\w+: #[0-9a-fA-F]{6}$' }) $"nsxiv: not a colour resource: ($resources | to nuon)"
    # plain Xft at Xwayland's 96 dpi with no Xft.dpi: the point size carries the scale GDK_SCALE gives gtk apps
    let size = $font.ui_size * (xwayland-scale-for $cfg)
    let text = $resources | append $"Nsxiv.bar.font: ($font.mono)-($size)" | str join "\n"
    let then = xrdb-merge-then $file

    file-text $file $"($text)\n" --generated --then $then
}
