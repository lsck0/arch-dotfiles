#!/usr/bin/env -S nu --no-config-file -I /var/lib/dotfiles/repo/scripts/lib
# a unit, not inline: discovery takes seconds and dispatchers run serially

use state.nu [file-lines]
use std/assert

const HOME_NETWORK = "/run/home-network"

def main [iface: string = "", action: string = ""]: nothing -> nothing {
    if $action != "up" { return }
    let home = file-lines $HOME_NETWORK
    if $iface not-in $home { return }
    assert ($iface != "") "printers-dispatcher: an event without an interface passed as home"
    assert ($iface !~ '[\s/]') $"printers-dispatcher: ($iface) is no interface name"
    ^systemctl start --no-block printers-sync.service
}
