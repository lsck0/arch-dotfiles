#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [switch-run root-run state-get state-set state-clear]

const FULL_PERCENT = 100
# on lasts until off or the next boot, when tlp.service puts base/tlp's charge_stop back: a mark on tmpfs
const MARK = "charge"
const MARK_VALUES = [on off]
# toggle-powermode's volatile states, beside the mark
const MARKS_FOREIGN = [powermode powersaver]

# Each battery's charge stop as the firmware holds it now.
def stops []: nothing -> list<int> {
    glob /sys/class/power_supply/BAT*/charge_control_end_threshold | each { open --raw $in | str trim | into int }
}

def lifted []: nothing -> bool {
    let mark = state-get $MARK --volatile
    assert ($mark in $MARK_VALUES) $"charge: the mark says ($mark), only on is ever written"
    $mark == on and (stops | any { $in >= $FULL_PERCENT })
}

# Full charge once: on lifts tlp's charge stop to full (tlp fullcharge), off puts the configured one back
# (tlp setcharge). get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    assert ($MARK not-in $MARKS_FOREIGN) $"charge: the mark ($MARK) is the power mode's own state"
    assert ($FULL_PERCENT <= 100) $"charge: no firmware holds a stop of ($FULL_PERCENT) percent"

    switch-run {
        label: "Full charge once"
        available: {|| (which tlp | is-not-empty) and ((lifted) or (stops | any { $in < $FULL_PERCENT })) }
        missing: "no charge stop below full to lift"
        is-on: {|| lifted }
        on: {||
            assert (which tlp | is-not-empty) "charge: turned on without asking whether it is available"
            root-run tlp fullcharge
            state-set $MARK on --volatile
            assert ((state-get $MARK --volatile) == on) "charge: the lift left no mark, off could not take it back"
        }
        off: {||
            root-run tlp setcharge
            state-clear $MARK --volatile
            assert ((state-get $MARK --volatile) == off) "charge: the mark outlives the lift"
        }
    } $action --json=$json
}
