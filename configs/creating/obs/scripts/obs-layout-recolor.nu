#!/usr/bin/env -S nu --no-config-file
# Recolours the stream layout's pages open in a running obs: a record of css variables, as json.

use std/assert
use ../../../desktop/quickshell/config/plugins/bar/widgets/obs-status.nu [obs-connect request socket-close]

def main [palette: string]: nothing -> nothing {
    let colours = $palette | from json
    assert ("accent" in $colours) $"obs-layout-recolor: no accent among ($colours | columns | str join ' ')"
    let socket = obs-connect
    # obs is closed: the pages read palette.css as they load
    if $socket == null { return }
    assert ($colours | values | all { $in !~ '[;{}]' }) "obs-layout-recolor: a value would end its css declaration"

    let event = {event_name: "dot-layout", event_data: {palette: $colours}}
    let pages = request $socket CallVendorRequest {vendorName: "obs-browser", requestType: emit_event, requestData: $event}
    socket-close $socket
    if $pages == null { error make {msg: "obs-layout-recolor: obs refused the colours, its pages keep the old ones"} }
}
