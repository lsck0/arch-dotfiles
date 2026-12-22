use module.nu *

export const meta = {reads: [desktop/hyprland], packages: {pacman: [gparted]}}

const WRAPPER = "/usr/local/bin/gparted-run"
const ACTION = "dev.lsck0.gparted.run"
const POLICY = "dev.lsck0.gparted.policy"

# root's detect sees no live Hyprland and root no gtk settings: the user layer hands the wrapper the session's scale and
# the palette's dark or light, so the entry is a theme output
export def theme [cfg: record, wallpaper: string] {
    let p = palette-load
    let mode = if $p == null or $p.light == "1" { "light" } else { "dark" }
    desktop-exec gparted.desktop /usr/bin/gparted --command pkexec --args [$WRAPPER (xwayland-scale-for $cfg | into string) $mode]
}

export def system [cfg: record] {
    let names = {ACTION: $ACTION, WRAPPER: $WRAPPER}

    [
        (file-render scripts/gparted-run.sh $WRAPPER {SCALE: (xwayland-scale-for $cfg)} --mode 755)
        (file-render $"config/($POLICY)" ("/usr/share/polkit-1/actions" | path join $POLICY) $names)
        (polkit-rules config/49-gparted.rules --values $names)
    ]
}
