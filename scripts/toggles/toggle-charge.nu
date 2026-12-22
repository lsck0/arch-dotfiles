#!/usr/bin/env -S nu --no-config-file
use lib.nu [switch-run root-run state-get state-set state-clear]

const FULL_PERCENT = 100
# on lasts until off or the next boot, when tlp.service puts base/tlp's charge_stop back: a mark on tmpfs
const MARK = "charge"

# Each battery's charge stop as the firmware holds it now.
def stops []: nothing -> list<int> {
    glob /sys/class/power_supply/BAT*/charge_control_end_threshold | each { open --raw $in | str trim | into int }
}

def lifted []: nothing -> bool {
    (state-get $MARK --volatile) == on and (stops | any { $in >= $FULL_PERCENT })
}

# Full charge once: on lifts tlp's charge stop to full (tlp fullcharge), off puts the configured one back
# (tlp setcharge). get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    switch-run {
        label: "Full charge once"
        available: {|| (which tlp | is-not-empty) and ((lifted) or (stops | any { $in < $FULL_PERCENT })) }
        missing: "no charge stop below full to lift"
        is-on: {|| lifted }
        on: {|| root-run tlp fullcharge; state-set $MARK on --volatile }
        off: {|| root-run tlp setcharge; state-clear $MARK --volatile }
    } $action --json=$json
}
