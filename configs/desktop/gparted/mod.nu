use module.nu *
use std/assert

export const meta = {reads: [desktop/hyprland], packages: {pacman: [gparted]}}

const WRAPPER = "/usr/local/bin/gparted-run"
const ACTION = "dev.lsck0.gparted.run"
const POLICY = "dev.lsck0.gparted.policy"

# root's detect sees no live Hyprland and root no gtk settings: the user layer hands the wrapper the session's scale and
# the palette's dark or light, so the entry is a theme output
export def theme [cfg: record, wallpaper: string] {
    let p = palette-load
    let scale = xwayland-scale-for $cfg
    # gparted-run.sh takes one digit; another value would reach gparted as a device
    assert ($scale >= 1 and $scale <= 4) $"gparted: gparted-run.sh takes no scale ($scale)"
    let mode = if $p == null or $p.light == "1" { "light" } else { "dark" }
    desktop-exec gparted.desktop /usr/bin/gparted --command pkexec --args [$WRAPPER ($scale | into string) $mode]
}

export def system [cfg: record] {
    let names = {ACTION: $ACTION, WRAPPER: $WRAPPER}
    let policy = open --raw $"config/($POLICY)"
    assert ($policy | str contains '<action id="@ACTION@">') "gparted: the rule and the policy name different actions"
    assert ($policy | str contains 'exec.path">@WRAPPER@<') "gparted: pkexec would fall back to its generic action"
    assert (open --raw config/49-gparted.rules | str contains '"@ACTION@"') "gparted: the rule never matches the wrapper's action"

    [
        (file-render scripts/gparted-run.sh $WRAPPER {SCALE: (xwayland-scale-for $cfg)} --mode 755)
        (file-render $"config/($POLICY)" ("/usr/share/polkit-1/actions" | path join $POLICY) $names)
        (polkit-rules config/49-gparted.rules --values $names)
    ]
}
