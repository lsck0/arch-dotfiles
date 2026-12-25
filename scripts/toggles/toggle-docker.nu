#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [switch-run service-switch]

const SERVICE = "docker.service"
const SOCKET = "docker.socket"

# Docker: get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    let switch = service-switch Docker $SERVICE $SOCKET
    assert (($SOCKET | path parse).stem == ($SERVICE | path parse).stem) $"docker: ($SOCKET) starts another service than ($SERVICE)"
    assert ("available" in $switch) "docker: a machine without it would offer the switch"
    switch-run $switch $action --json=$json
}
