use module.nu *

export const meta = {packages: {pacman: [proton-vpn-cli]}, volatile: true}

export def link [cfg: record] {
    # without NetworkManager (wsl) nmcli monitor ends at once and Restart= loops
    let wanted = (profile-has secrets) and (which nmcli | is-not-empty)
    [
        (link-commands scripts/auto-vpn.nu)
        (unit-file services/auto-vpn.service)
        (unit-switch auto-vpn.service $wanted --now)
    ]
}

export def system [cfg: record] {
    if (unit-installed proton.VPN.service) {
        dropin proton.VPN.service services/proton-vpn-kernel-headers.conf --name 10-kernel-headers.conf
    }
}
