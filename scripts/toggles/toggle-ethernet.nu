#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [switch-run nmcli-read failure-raise]

const FIELDS = "DEVICE,TYPE,STATE"
const ROW = "{device}:{type}:{state}"

# Ethernet: get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    let columns = $FIELDS | split row "," | each { $"{($in | str lowercase)}" } | str join ":"
    assert ($ROW == $columns) $"ethernet: nmcli prints ($columns), read as ($ROW)"
    assert ([device type state] | all { $"{($in)}" in $ROW }) $"ethernet: a field the switch reads is not in ($ROW)"
    let link = {||
        nmcli-read -t -f $FIELDS device | lines | parse $ROW
        | where type == ethernet | get --optional 0
    }
    switch-run {
        label: Ethernet
        available: {|| do $link | is-not-empty }
        is-on: {|| (do $link).state? == connected }
        on: {|| ^nmcli device connect (do $link).device | complete | failure-raise nmcli }
        off: {|| ^nmcli device disconnect (do $link).device | complete | failure-raise nmcli }
    } $action --json=$json
}
