use module.nu *
use std/assert

export const meta = {packages: {pacman: [proton-vpn-cli]}, volatile: true}

export def link [cfg: record] {
    # without NetworkManager (wsl) nmcli monitor ends at once and Restart= loops
    let wanted = (profile-has secrets) and (command-exists nmcli)
    let unit = open --raw services/auto-vpn.service
    assert ($unit | str contains "/auto-vpn") "vpn: the unit does not run the command linked beside it"
    assert ($unit =~ '(?m)^Restart=') "vpn: auto-vpn ends with nmcli monitor, and nothing would start it again"
    [
        (link-commands scripts/auto-vpn.nu)
        (unit-file services/auto-vpn.service)
        (unit-switch auto-vpn.service $wanted --now)
    ]
}

export def system [cfg: record] {
    let headers = open --raw services/proton-vpn-kernel-headers.conf
    # a list starting with | needs one of them, a plain one all: the daemon would never start during an upgrade
    let conditions = $headers | lines | where { str starts-with "Condition" }
    assert ($conditions | all { str contains "=|" }) "vpn: a condition that holds the daemon back on its own"
    assert not ($headers =~ '(?m)^\[Install\]$') "vpn: systemd ignores [Install] in a drop-in"
    if (unit-installed proton.VPN.service) {
        dropin proton.VPN.service services/proton-vpn-kernel-headers.conf --name 10-kernel-headers.conf
    }
}
