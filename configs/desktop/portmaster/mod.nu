use module.nu *
use ../../base/nftables/mod.nu [devtools-guard]

export const meta = {packages: {native: [portmaster-bin]}, volatile: true}

# vm-net's group: its sockets pass portmaster only for DoT to quad9, and it has no members
const VMNET = "vmnet"
# its api, which any local process reads without a credential; the ui that drives it runs as the owner
const API_PORT = 817

export def system [cfg: record] {
    if not ("/var/lib/portmaster" | path exists) { return [] }
    let reload = unit-restart portmaster-bypass.service --reload

    [
        (group-system $VMNET)
        (dropin portmaster.service services/dotfiles.conf)
        (file-copy config/config.json /var/lib/portmaster/config.json --then (unit-restart portmaster.service --if-running))
        (file-copy config/portmaster-bypass.nft /etc/nftables.d/portmaster-bypass.nft --then $reload)
        (file-copy scripts/portmaster-bypass-fill.sh /usr/local/bin/portmaster-bypass-fill --mode 755 --then $reload)
        (unit-file services/portmaster-bypass.service --enable --then $reload)
        (file-copy scripts/vm-net.nu /usr/local/bin/vm-net --mode 755)
        (polkit-rules config/49-vm-net.rules)
        (devtools-guard portmaster $API_PORT)
    ]
}

export def link [cfg: record] {
    if not ("/etc/xdg/autostart/portmaster-autostart.desktop" | path exists) { return [] }
    files-into (xdg config autostart) config/portmaster-autostart.desktop
}
