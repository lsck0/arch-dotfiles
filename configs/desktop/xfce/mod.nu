use module.nu *
use std/assert
use ../../core/wallust/scripts/font.nu [font-load]
use ../../core/wallust/scripts/palette.nu [ICON_THEMES]
use ../cursor/mod.nu [cursor-name cursor-size]

# The X11 session with floating windows, listed by desktop/ly. No xfdesktop, which would bring thunar: feh draws the
# wallpaper, and dolphin is the file manager.
export const meta = {
    deps: [desktop/cursor desktop/gtk]
    packages: {
        pacman: [
            feh network-manager-applet xfce4-appfinder xfce4-notifyd xfce4-panel xfce4-power-manager xfce4-pulseaudio-plugin
            xfce4-screensaver xfce4-screenshooter xfce4-session xfce4-settings xfwm4 xorg-server
        ]
    }
}

const GTK_THEME = "oomox-colors-oomox"
const ICON_SUFFIX = "-wal"
const PANEL = path self config/xfce4-panel.xml
const PLASMA_WAIT = "/usr/bin/plasma_waitforname"

# xfconfd keeps a channel it has read in memory and never rereads its file; a live session keeps its own until logout.
export def xfconf-reload []: nothing -> nothing {
    assert ($env.XDG_RUNTIME_DIR? | is-not-empty) "xfconf-reload: no user session whose xfconfd to restart"
    if (process-running xfce4-session) { return }
    ^systemctl --user try-restart xfconfd.service
}

def channel [name: string]: nothing -> path {
    assert ($name =~ '^[a-z0-9-]+$') $"xfce: ($name) is no channel's name"
    xdg config xfce4 xfconf xfce-perchannel-xml $"($name).xml"
}

export def link [cfg: record] {
    let session = open --raw config/xfce4-session.xml
    let clients = $session | lines | where $it =~ '"Client\d+_Command"' | length
    assert ($session | str contains $'name="Count" type="int" value="($clients)"') $"xfce: the session starts other than its ($clients) clients"
    assert ($session !~ '(?i)value="(thunar|xfdesktop)"') "xfce: the session starts a program the module does not install"
    let reload = then-step xfconf-reload
    let power = open --raw config/xfce4-power-manager.xml
    assert ($power =~ '"logind-handle-lid-switch" type="bool" value="true"') "xfce: the lid would not suspend"
    assert (open --raw config/nm-applet.desktop | str contains "OnlyShowIn=XFCE;") "xfce: nm-applet would start in Hyprland"

    [
        # generated: xfconfd rewrites these files in its own form, which is no edit to keep
        ([xfce4-session xfce4-power-manager xfce4-keyboard-shortcuts xfwm4] | each {|name|
            file-text (channel $name) (open --raw $"config/($name).xml") --generated --then $reload
        })
        # the panel saves every change made in it there, so only a new layout in the repo replaces the live one
        (exec xfce-panel [install -D --mode 644 $PANEL (channel xfce4-panel)]
            --key (open --raw $PANEL | hash sha256) --creates (channel xfce4-panel) --then $reload)
        (file-text (xdg config xfce4 helpers.rc) (open --raw config/helpers.rc) --generated)
        (files-into (xdg data xfce4 helpers) config/helpers/ghostty.desktop config/helpers/dolphin.desktop)
        (link-commands scripts/xfce-wallpaper.sh)
        # the package's entry starts it in every session but kde's and gnome's, beside quickshell's own network panel
        (files-into (xdg config autostart) config/nm-applet.desktop)
        # xfce4-notifyd is activatable under this name too and would take it before quickshell is up; XFCE starts its
        # own by the package's autostart entry
        (if ($PLASMA_WAIT | path exists) { files-into (xdg data dbus-1 services) config/org.freedesktop.Notifications.service })
    ]
}

export def theme [cfg: record, wallpaper: string] {
    let p = palette-load
    if $p == null { return [] }

    let font = font-load
    let icons = if $p.light == "1" { $ICON_THEMES.light } else { $ICON_THEMES.dark }
    let cursor = cursor-name ($cfg.deps?."desktop/cursor"?.active? | default false)
    let values = {
        GTK_THEME: $GTK_THEME, ICONS: $"($icons)($ICON_SUFFIX)", FONT: $"($font.family) ($font.ui_size)"
        MONO: $"($font.mono) ($font.ui_size)", CURSOR: $cursor, CURSOR_SIZE: (cursor-size $cfg.deps?."desktop/cursor"?)
    }
    assert ($values | values | all { ($in | into string) !~ '[<>&"]' }) $"xfce: a value breaks the xml: ($values | to nuon)"

    let settings = file-render config/xsettings.xml (channel xsettings) $values --generated --then (then-step xfconf-reload)
    assert ($settings.content !~ '@[A-Z_]+@') "xfce: a placeholder of xsettings.xml no value fills"
    [$settings]
}
