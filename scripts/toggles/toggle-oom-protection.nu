#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [switch-run service-switch]

const SERVICE = "systemd-oomd.service"
const SOCKET = "systemd-oomd.socket"

# OOM protection: get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    let switch = service-switch "OOM protection" $SERVICE $SOCKET
    assert (($SOCKET | path parse).stem == ($SERVICE | path parse).stem) $"oom: ($SOCKET) brings back another service than ($SERVICE)"
    assert ("available" in $switch) "oom: a system without oomd would offer the switch"
    switch-run $switch $action --json=$json
}
