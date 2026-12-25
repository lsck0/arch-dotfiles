#!/usr/bin/env -S nu --no-config-file

use std/assert

const DEVICE_TYPES = [ethernet wifi]

# the connected device carrying the default route with the lowest metric, else the first connected one
def default-route-device [devices: list<string>]: nothing -> any {
    let routes = try { ^ip -j route show default | from json } catch { [] }
    let device = $routes | where dev in $devices | sort-by { $in.metric? | default 0 } | get dev.0? | default ($devices | get 0?)
    assert (($device == null) == ($devices | is-empty)) $"default-route-device: ($device | to nuon) of ($devices | to nuon)"
    assert ($device == null or $device in $devices) $"default-route-device: ($device) is not connected"
    $device
}

def main [] {
    let connectivity = ^nmcli -t -f CONNECTIVITY general | complete | get stdout | str trim | default -e unknown
    let devices = ^nmcli -t -f DEVICE,TYPE,STATE dev status
        | lines | split column ":" name type state
        | where state == connected and type in $DEVICE_TYPES
        | get name
    let device = default-route-device $devices

    if $device == null {
        {connected: false, connectivity: $connectivity} | to json -r | print
        return
    }

    let mac = open $"/sys/class/net/($device)/address" | str trim
    assert ($mac =~ '^[0-9a-f]{2}(:[0-9a-f]{2}){5}$') $"network-details: ($device) with address ($mac)"
    assert ($connectivity != "") "network-details: no connectivity state"
    let show = ^nmcli -t -e no -f GENERAL.CONNECTION,IP4.ADDRESS dev show $device | lines | split column -n 2 ":" key value
    {
        connected: true
        connectivity: $connectivity
        device: $device
        connection: ($show | where key == GENERAL.CONNECTION | get value.0? | default "")
        ip4: ($show | where key starts-with IP4.ADDRESS | get value.0? | default "")
        mac: $mac
    } | to json -r | print
}
