use module.nu *
use std/assert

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
# back to the basic one, the database key in plain config.json. The flags files are what the launchers read on every
# start, a bare one from a terminal or autostart too: arch's electron wrapper (element and the other system-electron
# apps) and signal's own; an app with its own electron takes it in its desktop entry.
export const ELECTRON_SECRET_STORE = [--password-store=gnome-libsecret]

export def link [cfg: record] {
    # the launchers split a flags file at white space
    assert ($ELECTRON_SECRET_STORE | all { $in =~ '^--\S+$' }) $"link: ($ELECTRON_SECRET_STORE) is no list of flags"
    let decls = [
        (ini-merge (xdg config ZapZap ZapZap.conf) $ZAPZAP_SEEN)
        (file-text (xdg config electron-flags.conf) ($ELECTRON_SECRET_STORE | to text))
        (file-text (xdg config signal-desktop-flags.conf) ($ELECTRON_SECRET_STORE | to text))
        # no wayland flag on purpose: its push-to-talk helper reads keys through XInput only; Hyprland passes F13 to it
        (desktop-override teamspeak.desktop { desktop-set {Categories: "Network;Chat;Telephony;"} })
    ]

    let flags = $decls | decls-flatten | where target =~ '-flags\.conf$'
    assert ($flags | all { $in.content | str contains "--password-store=" }) "link: an app keeps its key in plain config.json"
    $decls
}
