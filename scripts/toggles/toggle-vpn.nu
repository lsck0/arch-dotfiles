#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [switch-run root-run proton-down homelab-down tunnel-want-set tunnel-want-check]
use ../lib/profile.nu [profile-has]
use ../lib/platform.nu [platform-load]
use ../lib/network.nu [WG_IFACE]

const REPO = path self ../..
const LINKS = "/sys/class/net"

# Homelab VPN: get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    assert ($WG_IFACE != "") $"vpn: ($LINKS) is always there, the tunnel would always read as up"
    assert ($REPO | path join platforms | path exists) $"vpn: no platform file under ($REPO), every machine would hide it"

    switch-run {
        label: "Homelab VPN"
        # the owner on a machine with a wg0 config; the platform file, since the facts' env vars exist only in a dot run
        available: {|| (profile-has secrets) and ((platform-load $REPO).facts.wireguard | is-not-empty) }
        is-on: {|| $LINKS | path join $WG_IFACE | path exists }
        # one tunnel at a time: proton's kill switch cuts wg0. wg0 first, so the link is never bare in between
        on: {||
            tunnel-want-set homelab
            try { root-run wg up } catch {|err|
                # a proton still dialing stays: there is no homelab to give way to
                tunnel-want-set proton
                error make {msg: $err.msg}
            }
            tunnel-want-check homelab { homelab-down }
            # never both: with proton still up, the homelab is the one that goes again
            try { proton-down } catch {|err| homelab-down; error make {msg: $err.msg} }
        }
        off: {|| homelab-down }
    } $action --json=$json
}
