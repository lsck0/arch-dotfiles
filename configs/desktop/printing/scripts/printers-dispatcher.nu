#!/usr/bin/env -S nu --no-config-file -I /var/lib/dotfiles/repo/scripts/lib
# a unit, not inline: discovery takes seconds and dispatchers run serially

use state.nu [file-lines]

const HOME_NETWORK = "/run/home-network"

def main [iface: string = "", action: string = "", ...rest: string]: nothing -> nothing {
    if $action != "up" { return }
    let home = file-lines $HOME_NETWORK
    if $iface not-in $home { return }
    ^systemctl start --no-block printers-sync.service
}
