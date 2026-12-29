use module.nu *
use std/assert

# The X11 session with floating windows, listed by desktop/ly: window manager, settings daemon and panel. No xfdesktop,
# which would bring thunar.
export const meta = {
    packages: {pacman: [xfce4-panel xfce4-session xfce4-settings xfwm4 xorg-server]}
}

export def link [cfg: record] {
    let session = open --raw config/xfce4-session.xml
    let clients = $session | lines | where $it =~ '"Client\d+_Command"' | length
    assert ($session | str contains $'name="Count" type="int" value="($clients)"') $"xfce: the session starts other than its ($clients) clients"
    assert ($session !~ '(?i)value="(thunar|xfdesktop)"') "xfce: the session starts a program the module does not install"

    file-copy config/xfce4-session.xml (xdg config xfce4 xfconf xfce-perchannel-xml xfce4-session.xml)
}
