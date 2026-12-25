use std/assert
use module.nu *

export const meta = {packages: {pacman: [systemd-resolvconf]}, native_only: [system]}

export def system [cfg: record] {
    let conf = open --raw config/resolved.conf | lines
    assert ("DNSOverTLS=yes" in $conf) "resolved: lookups would go out in the clear"
    let servers = $conf | parse --regex '^(Fallback)?DNS=(?<v>.*)$' | get v | each { split row " " } | flatten
    # without the name any certificate passes
    assert ($servers | all { $in =~ '#\S+$' }) $"resolved: a server without its tls name: ($servers | str join ' ')"

    [
        # reload, not restart: a restart drops NetworkManager's per-link dns (homelab split dns) until the link changes
        (file-copy config/resolved.conf /etc/systemd/resolved.conf.d/dotfiles.conf
            --then (unit-restart systemd-resolved.service --reload))
        (file-link /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf)
        (unit-enable systemd-resolved.service --now)
    ]
}
