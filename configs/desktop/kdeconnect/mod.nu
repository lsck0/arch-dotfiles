# The phone link: KDE Connect's daemon runs only in a graphical session; `phone` sends to it.
use module.nu *
use ini.nu [ini-rows]
use std/assert

export const meta = {
    packages: {pacman: [kdeconnect libnotify wl-clipboard]}
    # the per-device clipboard config follows the paired devices in kdeconnect's own state
    volatile: true
}

# each declared on or off: ini-merge cannot undo a dropped key, so one taken off plugins_off is switched back on
const PLUGINS_GOVERNED = [
    kdeconnect_notifications kdeconnect_sendnotifications kdeconnect_sms kdeconnect_contacts kdeconnect_mousepad
    kdeconnect_remotekeyboard kdeconnect_runcommand kdeconnect_lockdevice kdeconnect_shareinputdevices
    kdeconnect_shareinputdevicesremote kdeconnect_digitizer kdeconnect_presenter
]

export const options = {
    plugins_off: {
        type: list<string>
        # chats and contacts stay on the phone, and nothing on it drives this machine
        default: $PLUGINS_GOVERNED
        choices: $PLUGINS_GOVERNED
        doc: ("KDE Connect plugins turned off for every paired device on each apply; drop one to use it (phone "
            + "notifications, SMS, the phone as remote or presenter)")
        label: "Plugins off"
        apply: relink
        scope: user
    }
    clipboard_auto: {
        type: bool
        default: false
        doc: "Send every desktop copy to the paired phone, passwords from a password manager excluded"
        label: "Clipboard to phone on copy"
        apply: relink
        scope: user
    }
}

const CLIPBOARD_PLUGIN = "kdeconnect_clipboard"
# the user dir's activation file shadows the package's, which would start the daemon on any login
const DBUS_SERVICE = "org.kde.kdeconnect.service"
const DBUS_RELOAD = [busctl --user call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus ReloadConfig]
const DEVICES_PATH = "/modules/kdeconnect/devices"

# a running daemon keeps a device's plugins loaded until told to reload them; a stopped one reads the config on start.
# The id is the phone's own, so it reaches sh as an argument, never as script text.
def device-plugins-reload [id: string]: nothing -> list<string> {
    let script = '! busctl --user --auto-start=no status org.kde.kdeconnect >/dev/null 2>&1 ||
        exec busctl --user --auto-start=no call org.kde.kdeconnect "$0" org.kde.kdeconnect.device reloadPlugins'
    [sh -c $script $"($DEVICES_PATH)/($id)"]
}

export def link [cfg: record] {
    # a governed clipboard plugin would be off, and clipboard_auto then does nothing
    assert ($CLIPBOARD_PLUGIN not-in $PLUGINS_GOVERNED) "kdeconnect: plugins_off can turn off what clipboard_auto needs"
    let service = open --raw $"config/($DBUS_SERVICE)"
    assert ($service | str contains "\nSystemdService=kdeconnectd.service") "kdeconnect: D-Bus starts the daemon past its unit"
    let config = xdg config kdeconnect
    let trusted = $config | path join trusted_devices

    let ids = if ($trusted | path exists) {
        ini-rows (open --raw $trusted) | get section | uniq | where $it != ""
    } else { [] }

    let clipboard = {General: {autoShare: ($cfg.clipboard_auto | into string), sendPassword: "false"}}
    let plugins = {Plugins: ($PLUGINS_GOVERNED | each {|p| {$"($p)Enabled": ($p not-in $cfg.plugins_off | into string)} } | into record)}
    assert equal ($plugins.Plugins | columns | length) ($PLUGINS_GOVERNED | length) "kdeconnect: a plugin is governed twice"
    let off = $plugins.Plugins | values | where $it == "false" | length
    assert equal $off ($cfg.plugins_off | uniq | length) "kdeconnect: plugins_off names one no key turns off"

    [
        (link-commands scripts/phone.nu)
        (unit-file services/kdeconnectd.service)
        (file-copy $"config/($DBUS_SERVICE)" (xdg data dbus-1 services $DBUS_SERVICE) --then $DBUS_RELOAD)
        ($ids | each {|id| ini-merge ($config | path join $id $CLIPBOARD_PLUGIN config) $clipboard })
        ($ids | each {|id| ini-merge ($config | path join $id config) $plugins --then (device-plugins-reload $id) })
    ]
}
