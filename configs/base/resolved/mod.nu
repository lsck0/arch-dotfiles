use module.nu *

export const meta = {packages: {pacman: [systemd-resolvconf]}, native_only: [system]}

export def system [cfg: record] {
    [
        # reload, not restart: a restart drops NetworkManager's per-link dns (homelab split dns) until the link changes
        (file-copy config/resolved.conf /etc/systemd/resolved.conf.d/dotfiles.conf
            --then (unit-restart systemd-resolved.service --reload))
        (file-link /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf)
        (unit-enable systemd-resolved.service --now)
    ]
}
