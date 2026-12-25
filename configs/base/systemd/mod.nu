use std/assert
use module.nu *
export use ../boot/scripts/boot.nu [cmdline-set]

export const meta = {packages: {pacman: [nss-mdns], native: [bluez bluez-obex bluez-utils thermald]}, volatile: true}

const POWER_KEY_ACTIONS = [ignore poweroff reboot suspend hibernate hybrid-sleep suspend-then-hibernate lock]

export const options = {
    mem_sleep: {
        type: string?
        default: null
        choices: [s2idle deep]
        doc: "Suspend mode written to /sys/power/mem_sleep; unset, the firmware's default"
        label: "Suspend mode"
    }
    power_key: {
        type: string
        default: suspend
        choices: $POWER_KEY_ACTIONS
        doc: "What a short press of the power key does, logind.conf(5) HandlePowerKey"
        label: "Power key"
    }
    power_key_long_press: {
        type: string
        default: poweroff
        choices: $POWER_KEY_ACTIONS
        doc: "What a long press of the power key does, logind.conf(5) HandlePowerKeyLongPress"
        label: "Power key long press"
    }
    lid_switch: {
        type: string
        default: suspend
        choices: $POWER_KEY_ACTIONS
        doc: "What closing the lid does, logind.conf(5) HandleLidSwitch; lock or ignore keeps a clamshell machine running"
        label: "Lid close"
    }
    lid_switch_external_power: {
        type: string?
        default: null
        choices: $POWER_KEY_ACTIONS
        doc: "What closing the lid does on external power, HandleLidSwitchExternalPower; unset, as on battery"
        label: "Lid close on power"
    }
    ntp_servers: {
        type: list<string>
        default: []
        doc: "Time servers timesyncd asks, timesyncd.conf(5) NTP; empty, Arch's pool (a network that blocks it needs its own)"
        label: "NTP servers"
    }
    bluetooth_auto_enable: {
        type: bool
        default: false
        doc: "Power bluetooth adapters on at boot and when plugged in"
        label: "Bluetooth on at boot"
    }
}

const KBD_DROPIN = "systemd-backlight@.service"
const AVAHI_ALIAS = "/etc/systemd/system/dbus-org.freedesktop.Avahi.service"
const ENABLED = [avahi-daemon.socket bluetooth.service fstrim.timer]
# unused (luks binds pcr 7+15, cryptenroll makes the srk); systemd 258 fails them on a tpm without nvpcr indices
const TPM_EARLY = "systemd-tpm2-setup-early.service"
const TPM_UNUSED = [systemd-pcrproduct.service systemd-pcrlogin@.service $TPM_EARLY]
const MASKED = [NetworkManager-wait-online.service ...$TPM_UNUSED]
# the user preset enables these but arch never applies user presets, so they are linked as --global enable would
const USER_PRESET = [[unit target]; [systemd-tmpfiles-setup.service basic.target] [systemd-tmpfiles-clean.timer timers.target]]

# The units this layer's systemd knows.
def installed [units: list<string>]: nothing -> list<string> {
    assert ($units | all { $in =~ '\.(service|socket|timer)$' }) $"installed: not all units: ($units | str join ' ')"
    assert equal ($units | uniq --repeated) [] "installed: a unit declared twice"
    $units | where {|u| unit-installed $u }
}

def binfmt-rules []: nothing -> list<string> {
    [/usr/lib /etc /run] | each {|d| glob ($d | path join binfmt.d *.conf) } | flatten | path basename
}

export def system [cfg: record] {
    assert ($ENABLED | all { $in not-in $MASKED }) "systemd: a unit both enabled and masked"
    assert ($TPM_EARLY in $MASKED) $"systemd: ($TPM_EARLY) is masked in the initrd alone"
    assert ($USER_PRESET.target | all { str ends-with ".target" }) $"systemd: no targets: ($USER_PRESET.target | str join ' ')"
    # a machine without a way to end a hang needs its plug pulled
    assert ($cfg.power_key_long_press in $POWER_KEY_ACTIONS) $"systemd: the power key does ($cfg.power_key_long_press)"
    assert ($cfg.mem_sleep in [null ...$options.mem_sleep.choices]) $"systemd: the kernel knows no mem_sleep ($cfg.mem_sleep)"
    if ($cfg.ntp_servers | any { $in !~ '^[^\s\[\]=]+$' }) {
        error make {msg: $"systemd: ntp_servers ($cfg.ntp_servers | to nuon) are not all host names"}
    }

    [
        (if (unit-installed proton.VPN.service) { unit-disable proton.VPN.service })
        (installed $ENABLED | each {|u| unit-enable $u })
        (if (unit-installed paccache.timer) { unit-enable paccache.timer --now })
        (if (unit-installed avahi-daemon.service) { file-link /usr/lib/systemd/system/avahi-daemon.service $AVAHI_ALIAS })
        # geoclue looks for gps sources over avahi, which stays off away from home: each lookup fails an activation
        (if (unit-installed geoclue.service) {[
            (file-text /etc/geoclue/conf.d/90-no-network-nmea.conf "[network-nmea]\nenable=false\n")
            (dropin geoclue.service services/geoclue-startup.conf --name 10-startup.conf)
        ]})
        (if (unit-installed bluetooth.service) {[
            (ini-merge /etc/bluetooth/main.conf {Policy: {AutoEnable: ($cfg.bluetooth_auto_enable | into string)}})
            (dropin bluetooth.service services/bluetooth-config-mode.conf --name 10-config-mode.conf)
        ]})
        (if (open --raw /proc/cpuinfo | str contains GenuineIntel) and (unit-installed thermald.service) {
            unit-enable thermald.service
        })
        (installed $MASKED | each {|u| unit-mask $u })
        # wine's rule alone needs no unit, whose automount holds sysinit.target ~1 s; any other rule unmasks it
        (if (unit-installed systemd-binfmt.service) and (binfmt-rules | where $it != wine.conf | is-empty) {
            unit-mask systemd-binfmt.service
        })
        # the initrd copies the unit from /usr/lib without the /etc mask, so mask it there too
        (if $env.FORM_FACTOR? != "wsl" { step cmdline-set $"rd.systemd.mask=($TPM_EARLY)" })
        (if $env.FORM_FACTOR? == "laptop" { dropin $KBD_DROPIN services/kbd-backlight.conf })
        (file-copy config/user-stop-timeout.conf /etc/systemd/user.conf.d/10-stop-timeout.conf)
        (file-render config/logind.conf /etc/systemd/logind.conf.d/10-keys.conf
            {POWER_KEY: $cfg.power_key, POWER_KEY_LONG_PRESS: $cfg.power_key_long_press}
            --then (unit-restart systemd-logind.service --reload --if-running))
        (if $cfg.lid_switch != "suspend" or $cfg.lid_switch_external_power != null {
            let power = $cfg.lid_switch_external_power | default $cfg.lid_switch
            let text = $"[Login]\nHandleLidSwitch=($cfg.lid_switch)\nHandleLidSwitchExternalPower=($power)\n"
            file-text /etc/systemd/logind.conf.d/20-lid.conf $text --then (unit-restart systemd-logind.service --reload --if-running)
        })
        (if ($cfg.ntp_servers | is-not-empty) {
            let text = $"[Time]\nNTP=($cfg.ntp_servers | str join ' ')\n"
            file-text /etc/systemd/timesyncd.conf.d/10-servers.conf $text --then (unit-restart systemd-timesyncd.service --if-running)
        })
        (if $cfg.mem_sleep != null {
            file-text /etc/systemd/sleep.conf.d/10-mem-sleep.conf $"[Sleep]\nMemorySleepMode=($cfg.mem_sleep)\n"
        })
        ($USER_PRESET | each {|p| file-link $"/usr/lib/systemd/user/($p.unit)" $"/etc/systemd/user/($p.target).wants/($p.unit)" })
    ]
}

# the bus names gnome-keyring's dbus activation files claim, each starting a second, foreground daemon beside pam's
const KEYRING_NAMES = [org.freedesktop.secrets org.gnome.keyring org.freedesktop.impl.portal.Secret]

# A secret asked for before the session's keyring is up activates keyring-secrets.service instead, which hands it to
# pam's daemon and fails before the login: one daemon, the one pam unlocks.
def keyring-activation []: nothing -> list<record> {
    assert equal ($KEYRING_NAMES | uniq --repeated) [] "keyring-activation: one name's file written twice"
    let unit = open --raw services/keyring-secrets.service
    assert ($unit | str contains "--components=secrets\n") "keyring-activation: the unit starts no secrets component"
    $KEYRING_NAMES | each {|name|
        let text = $"[D-BUS Service]\nName=($name)\nExec=/usr/bin/false\nSystemdService=keyring-secrets.service\n"
        file-text (xdg data dbus-1 services $"($name).service") $text
    }
}

export def link [cfg: record] {
    [
        (installed [gnome-keyring-daemon.service gnome-keyring-daemon.socket] | each {|u| unit-mask $u --now })
        # its secrets component waits for --start, which gnome's OnlyShowIn=GNOME autostart entry would send
        (if (command-exists gnome-keyring-daemon) {
            [(unit-file services/keyring-secrets.service --enable)] ++ (keyring-activation)
        })
        (installed [pipewire-pulse.service pipewire-pulse.socket] | each {|u| unit-enable $u })
    ]
}
