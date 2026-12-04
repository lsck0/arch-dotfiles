use module.nu *

export const meta = {packages: {pacman: [teamspeak6-client]}}

export def link [cfg: record] {
    # X11 on purpose: its push-to-talk helper reads keys through XInput only; Hyprland passes F13 to it
    desktop-override teamspeak6-client.desktop { desktop-set {Categories: "Network;Chat;Telephony;"} }
}
