#!/usr/bin/env -S nu --no-config-file -I @DOTFILES@/configs/base/ssh/scripts
# Wakes the desktop through the homelab router, unlocks its disk when asked, then ssh-es in through the knock.
use std/assert
use wake.nu [host-wake knock-open]

const ROUTER = "@ROUTER@"
const ROUTER_TUNNEL = "@ROUTER_TUNNEL@"
const PC = "@HOST@"
const KNOCK = [@KNOCK@]
const PORT = "@PORT@"
# base/boot/remote-unlock's tinysshd (tinysshd.conf): the initramfs asks there for the LUKS passphrase
const UNLOCK_PORT = "@UNLOCK_PORT@"

def main []: nothing -> nothing {
    let config = {
        host: $PC, port: ($PORT | into int), knock: $KNOCK, router: $ROUTER
        router_tunnel: (if $ROUTER_TUNNEL == "" { null } else { $ROUTER_TUNNEL }), unlock_port: ($UNLOCK_PORT | into int)
    }

    assert ($config.host != "") "wake-pc: rendered without a host to wake"
    assert ($config.router not-in ["" $config.host]) $"wake-pc: ($config.router) cannot wake ($config.host)"
    if not (knock-open $config 1) { host-wake $config --unlock-interactive }
    exec sshk $PC
}
