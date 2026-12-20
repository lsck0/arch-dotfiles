use module.nu *

export const meta = {
    packages: {
        pacman: [
            chatuino-bin element-desktop hexchat proton-mail-bin proton-meet-bin signal-desktop teamspeak zapzap
        ]
    }
}

const ZAPZAP_SEEN = {
    website: {open_page: "false"}
    onboarding: {initial_setup_completed: "true"}
    notification: {donation_message: "true"}
}
# electron picks its secret store from XDG_CURRENT_DESKTOP, which hyprland is not: without the store named it falls
# back to the basic one, the database key in plain config.json
export const ELECTRON_SECRET_STORE = [--password-store=gnome-libsecret]

export def link [cfg: record] {
    [
        (ini-merge (xdg config ZapZap ZapZap.conf) $ZAPZAP_SEEN)
        (desktop-exec signal.desktop signal-desktop --args $ELECTRON_SECRET_STORE)
        (desktop-exec io.element.Element.desktop /usr/bin/element-desktop --args $ELECTRON_SECRET_STORE)
        # no wayland flag on purpose: its push-to-talk helper reads keys through XInput only; Hyprland passes F13 to it
        (desktop-override teamspeak.desktop { desktop-set {Categories: "Network;Chat;Telephony;"} })
    ]
}
