use std/assert
use module.nu *

export const meta = {packages: {pacman: [jetbrains-toolbox]}}

export const options = {
    autostart: {type: bool, default: false, doc: "Toolbox starts with the session", label: "Autostart"}
}

export def link [cfg: record] {
    # toolbox rewrites its autostart entry on every start, so the generated unit is masked
    let unit = "app-jetbrains\\x2dtoolbox@autostart.service"
    # systemd's generator escapes the dash of jetbrains-toolbox.desktop: the plain name masks a unit nothing starts
    assert ($unit | str contains '\x2d') $"jetbrains: ($unit) is not the escaped name"
    assert equal ($unit | str replace '\x2d' "-") app-jetbrains-toolbox@autostart.service "jetbrains: another app's autostart would be masked"
    if not $cfg.autostart { unit-mask $unit }
}
