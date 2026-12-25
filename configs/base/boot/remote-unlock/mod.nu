# Remote LUKS unlock: tinyssh in a mkinitcpio-systemd-tool initramfs, reached over ethernet or the home wifi.

use std/assert
use module.nu *
use ../scripts/boot.nu [cmdline-set cmdline-unset hooks-read hooks-write hooks-insert CMDLINE MKINITCPIO]

export const options = {
    ssh_unlock: {
        type: bool
        default: false
        doc: "Wake-on-lan this machine, then ssh into the initramfs to unlock LUKS remotely"
        label: "Remote unlock"
        apply: reboot
    }
    wifi: {
        type: bool
        default: false
        doc: "Also join the home wifis (configs/secrets/keys/wifi) in the initramfs; their keys are written into the image"
        label: "Remote unlock over wifi"
        apply: reboot
    }
}

export const meta = {
    volatile: true
    deps: [base/boot/luks]
    secrets: [wifi ssh/public.asc "initramfs-ssh/{host}/sshkeydir/.ed25519.sk"]
}

const PACKAGES = [busybox mkinitcpio-systemd-tool tinyssh tinyssh-convert]
const HOOK = "systemd-tool"
const TOOL_DIR = "/etc/mkinitcpio-systemd-tool"
const AUTHORIZED_KEYS = $"($TOOL_DIR)/config/authorized_keys"
const KEYDIR = "/etc/tinyssh/sshkeydir"
const UNITS = [initrd-network.service initrd-tinysshd.service]
# networkd and the sockets it brings up (its Sockets=): a socket left listening on the real system is hit by link
# events and resolved lookups, starts networkd, whose condition fails, and dies of its trigger limit. networkd's
# Wants= also pulls persistent-storage, BindsTo it, which fails as a dependency of the skipped networkd unless it
# skips on the same condition (its own !/etc/initrd-release then keeps it off everywhere)
const NETWORKD_UNITS = [
    systemd-networkd.service systemd-networkd.socket systemd-networkd-varlink.socket
    systemd-networkd-varlink-metrics.socket systemd-networkd-resolve-hook.socket
    systemd-networkd-persistent-storage.service
]
const HOOK_INSTALL = $"/usr/lib/initcpio/install/($HOOK)"
# tinyssh's secret key is the 32-byte seed, then the public key
const ED25519_SEED_BYTES = 32
const ED25519_SK_BYTES = 64
const WIFI_UNIT = "initrd-wifi@.service"
const WIFI_CONF = $"($TOOL_DIR)/config/initrd-wifi.conf"
const WIFI_RULES = $"($TOOL_DIR)/config/initrd-wifi.rules"
const NEEDNET = "rd.neednet=1"
const NEEDNET_KEY = "rd.neednet"

export def packages [cfg: record]: nothing -> record {
    assert ($"mkinitcpio-($HOOK)" in $PACKAGES) $"remote-unlock: no package brings the ($HOOK) hook"
    {native: (if $cfg.ssh_unlock { $PACKAGES } else { [] })}
}

export def system [cfg: record] {
    if not $cfg.ssh_unlock {
        # the package may be gone first; its leftovers (wifi psks, authorized_keys, rd.neednet) still go
        if not (teardown-needed [$HOOK_INSTALL $WIFI_CONF $AUTHORIZED_KEYS] $CMDLINE) { return [] }
        return ($UNITS | each { unit-disable $in } | append (step teardown))
    }

    assert ("initrd-tinysshd.service" in $UNITS) "remote-unlock: a drop-in for a tinyssh that is never enabled"
    assert ("initrd-network.service" in $UNITS) "remote-unlock: a drop-in for a network that is never enabled"
    # an initrd unit under the networkd drop-in would never start in the initrd it exists for
    assert ($UNITS | all { $in not-in $NETWORKD_UNITS }) "remote-unlock: an initrd unit is also a networkd one"
    assert ($NETWORKD_UNITS | all { str starts-with "systemd-networkd" }) "remote-unlock: the initrd-only condition on a foreign unit"
    assert ("systemd-networkd.service" in $NETWORKD_UNITS) "remote-unlock: networkd itself would run on the real system"

    if not (command-exists tinysshd) or not ($HOOK_INSTALL | path exists) { return [] }

    [
        (step keys)
        (file-copy config/mkinitcpio-systemd-tool.conf $"($TOOL_DIR)/mkinitcpio-systemd-tool.conf")
        # the stock file matches eth* only
        (file-copy config/initrd-network.network $"($TOOL_DIR)/network/initrd-network.network")
        (dropin initrd-tinysshd.service services/tinysshd.conf)
        (dropin initrd-network.service services/initrd-network.conf)
        ($NETWORKD_UNITS | each { dropin $in services/networkd-initrd-only.conf --name 10-initrd-only.conf })
        # the systemd-tool hook puts enabled units in the image, ConditionPathExists keeps them off the real system
        ($UNITS | each { unit-enable $in })
        (wifi $cfg.wifi)
        (step wire)
    ]
}

# Whether any of the files exists or the kernel cmdline file still carries rd.neednet=1.
export def teardown-needed [files: list<path>, cmdline: path]: nothing -> bool {
    assert ($files | is-not-empty) "teardown-needed: no file to look for"
    assert ($cmdline not-in $files) $"teardown-needed: ($cmdline) always exists, it cannot mark a leftover"
    ($files | any { path exists }) or (
        ($cmdline | path exists) and $NEEDNET in (open --raw $cmdline | str trim | split row " "))
}

def wifi [enabled: bool]: nothing -> list {
    assert (($WIFI_CONF | path dirname) == ($WIFI_RULES | path dirname)) "remote-unlock: the wifi config and its udev rules are apart"
    # a template: the rules start one instance per interface
    assert ($WIFI_UNIT =~ '@\.service$') $"remote-unlock: ($WIFI_UNIT) takes no interface"
    if not $enabled { return [(step wifi-teardown)] }
    if not (($WIFI_CONF | path exists) or (system-secret wifi | path exists)) { return [(step wifi-conf)] }

    [
        (step wifi-conf)
        (file-copy config/initrd-wifi.rules $WIFI_RULES)
        (unit-file $"services/($WIFI_UNIT)")
        (dropin initrd-network.service services/initrd-network-wifi.conf)
    ]
}

# The initrd wifi config from configs/secrets/keys/wifi (ssid, tab, passphrase); without secrets, what is there stays.
export def wifi-conf []: nothing -> nothing {
    assert ("wifi" in $meta.secrets) "remote-unlock: wifi is read but not declared in secrets"
    let wifi = system-secret wifi

    if not ($wifi | path exists) {
        if not ($WIFI_CONF | path exists) {
            print "note: remote-unlock: configs/secrets/keys/wifi not readable, unlock the secrets and rerun; the initramfs stays wired only"
        }
        return
    }

    let networks = file-lines $wifi | each {|line|
        let fields = $line | split row "\t"

        if ($fields | length) != 2 { error make {msg: "remote-unlock: configs/secrets/keys/wifi is not one ssid<tab>passphrase per line"} }

        # the passphrase goes in on stdin, never argv; wpa_passphrase's comments repeat it in plain, so they all go
        $fields.1 | ^wpa_passphrase $fields.0 | lines | where not ($it | str trim | str starts-with "#")
    } | flatten

    assert (not ($networks | any { $in =~ '^\s*#' })) "remote-unlock: a comment line, the passphrase in plain, stays in the wifi config"
    if not ($WIFI_CONF | path dirname | path exists) { ^install -dm700 ($WIFI_CONF | path dirname) }

    # create the file 0600 before writing the psk= lines; save --force keeps the mode of an existing file
    ^install -m600 /dev/null $WIFI_CONF
    ["ctrl_interface=/run/wpa_supplicant" ...$networks ""] | str join "\n" | save --force $WIFI_CONF
}

export def wifi-teardown []: nothing -> nothing {
    assert ($WIFI_CONF | str starts-with $"($TOOL_DIR)/") $"remote-unlock: ($WIFI_CONF) is not the tool's to remove"
    rm --force $WIFI_CONF
}

export def keys []: nothing -> nothing {
    assert ("ssh/public.asc" in $meta.secrets) "remote-unlock: the public key is read but not declared in secrets"
    let secret_key = host-file (system-secret initramfs-ssh) sshkeydir .ed25519.sk

    if ($secret_key | path exists) and (ls $secret_key | get 0.size | into int) == $ED25519_SK_BYTES {
        let public = open --raw $secret_key | into binary | bytes at $ED25519_SEED_BYTES..
        assert equal ($public | bytes length) ($ED25519_SK_BYTES - $ED25519_SEED_BYTES) "remote-unlock: the host key's public half is cut short"
        ^install -dm700 $KEYDIR
        ^install -m600 $secret_key $"($KEYDIR)/.ed25519.sk"
        $public | save --force $"($KEYDIR)/ed25519.pk"
    } else if not ($"($KEYDIR)/.ed25519.sk" | path exists) {
        ^install -dm700 ($KEYDIR | path dirname)
        ^tinysshd-makekey $KEYDIR
        let backup = host-file configs/secrets/keys/initramfs-ssh
        print ("note: remote-unlock: generated a new initramfs host key; back it up: "
            + $"mkdir -p ($backup) && sudo cp -r ($KEYDIR) ($backup)/sshkeydir && sudo chown -R $USER: ($backup)")
    }

    let pubkey = system-secret ssh/public.asc
    if ($pubkey | path exists) and (open --raw $pubkey | str starts-with "ssh-") {
        ^install -Dm600 $pubkey $AUTHORIZED_KEYS
    } else if not ($AUTHORIZED_KEYS | path exists) {
        # locked with a key already installed keeps that key, so only a missing one is worth the note
        print ("note: remote-unlock: configs/secrets/keys/ssh/public.asc not readable, unlock the secrets and rerun; "
            + "no authorized_keys installed")
    }
}

# Runs after sd-encrypt is placed, so the cryptsetup machinery it feeds is in place.
export def wire []: nothing -> nothing {
    if not ($AUTHORIZED_KEYS | path exists) {
        unwire
        return
    }

    let hooks = hooks-read
    assert ($NEEDNET | str starts-with $"($NEEDNET_KEY)=") $"remote-unlock: ($NEEDNET) is not what unwire takes back"

    if $HOOK not-in $hooks {
        let anchor = [sd-encrypt filesystems] | where $it in $hooks | get --optional 0

        if $anchor == null {
            error make {msg: "remote-unlock: no sd-encrypt or filesystems hook to anchor systemd-tool"}
        }

        let placed = hooks-insert $hooks $HOOK $anchor --after=($anchor == sd-encrypt)
        let order = $placed | where $it in [$HOOK filesystems]
        if $order == [filesystems $HOOK] {
            error make {msg: $"remote-unlock: ($HOOK) would come after the root's mount, fix HOOKS: ($placed | str join ' ')"}
        }
        hooks-write $placed
    }

    cmdline-set $NEEDNET
}

def unwire []: nothing -> nothing {
    if ($MKINITCPIO | path exists) {
        hooks-write (hooks-read | where $it != $HOOK)
    }
    cmdline-unset $NEEDNET_KEY
}

export def teardown []: nothing -> nothing {
    # the key that opens the machine: gone only from the tool's own dir, never ~/.ssh
    assert ($AUTHORIZED_KEYS | str starts-with $"($TOOL_DIR)/") $"remote-unlock: ($AUTHORIZED_KEYS) is not the tool's to remove"
    wifi-teardown
    rm --force $AUTHORIZED_KEYS
    unwire
}
