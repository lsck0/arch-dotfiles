#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [switch-run toggle-run shell-call state-get state-set state-file]

const PARTS = [keep-awake nightlight]
# what a reboot resets (a transient unit, a runtime file) while focus' own state persists
const PARTS_VOLATILE = [keep-awake]
const GRADING_PRESET = "grayscale"

# Whether part ends in state; its get decides, since a part whose own flip is busy exits 0 unchanged.
def part-switch [name: string, state: string]: nothing -> bool {
    assert ($name in $PARTS) $"part-switch: ($name) is no part of focus"
    assert ($state in [on off]) $"part-switch: ($name) is a switch, it never ends in ($state)"
    let flipped = try { toggle-run $name $state o+e> /dev/null; true } catch { false }
    if not $flipped { return false }
    (try { toggle-run $name get | str trim } catch { "error" }) == $state
}

# Focus' own hold on dnd: OBS, a screen share or I may want it as well, so letting go need not turn it off.
def dnd-hold [holding: bool]: nothing -> bool {
    assert ("dnd" not-in $PARTS) "dnd-hold: dnd as a part is my own switch, off would end every hold"
    let reply = try { shell-call notifications setFocusDnd ($holding | into string) | str trim } catch { "error" }
    assert ($reply != off or not $holding) "dnd-hold: the shell stayed loud"
    $reply in [on off]
}

# At session start (toggles-reapply.service): the volatile parts a focus left on turn on again.
def "main reapply" [] {
    assert ($PARTS_VOLATILE | all { $in in $PARTS }) $"focus: ($PARTS_VOLATILE) come back after a reboot, off would leave one on"
    if (state-get focus) != on { return }

    let states = try { open --raw (state-file focus-previous) | from nuon } catch { [] }
    let parts = $PARTS_VOLATILE | where {|name| ($states | where name == $name | get state.0? | default off) != on }

    with-env {TOGGLES_QUIET: "1"} {
        for part in $parts { if not (part-switch $part on) { print --stderr $"focus mode: ($part) stays off" } }
    }
}

# Focus mode: get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    let previous = state-file focus-previous
    assert ("color-grading" not-in $PARTS) "focus: grading holds a preset, off would lose it to a plain on"
    switch-run {
        label: "Focus mode"
        is-on: {|| (state-get focus) == on }
        on: {||
            let states = $PARTS | append color-grading | each {|name|
                {name: $name, state: (try { toggle-run $name get | str trim } catch { "off" })}
            }

            $states | to nuon | save --force $previous
            assert ((open --raw $previous | from nuon) == $states) "focus: the states to restore were not kept, nothing is switched yet"

            # quiet: each part's toast would land in history under the dnd it turns on, then all pop up on leaving
            let failed = with-env {TOGGLES_QUIET: "1"} {
                let parts = $states | where name in $PARTS and state != on | get name
                    | where {|name| not (part-switch $name on) }
                let grading = try { toggle-run color-grading set $GRADING_PRESET o+e> /dev/null; [] } catch { [color-grading] }
                (if (dnd-hold true) { [] } else { [dnd] }) ++ $parts ++ $grading
            }

            # focus is on with the parts that switched; off restores them all from the record above
            state-set focus on
            if ($failed | is-not-empty) { {said: $"Turned on, without ($failed | str join ', ')"} }
        }
        off: {||
            let states = try { open --raw $previous | from nuon } catch { [] }
            let preset = $states | where name == color-grading | get state.0? | default off

            let begun = try { (ls $previous).0.modified } catch { date now }

            let stuck = with-env {TOGGLES_QUIET: "1"} {
                # a focus from before it held dnd by itself turned my own switch on, and has it in its record
                if ($states | where name == dnd | get state.0?) == off { try { toggle-run dnd off o+e> /dev/null } }
                let failed = $PARTS | where {|name| ($states | where name == $name | get state.0? | default off) != on }
                    | where {|name| not (part-switch $name off) }
                let grading = try { toggle-run color-grading set $preset o+e> /dev/null; [] } catch { [color-grading] }
                (if (dnd-hold false) { [] } else { [dnd] }) ++ $failed ++ $grading
            }

            # a part that stayed on keeps focus on and its restore record, so the next off tries it again
            if ($stuck | is-not-empty) { error make {msg: $"focus mode: still on: ($stuck | str join ', ')"} }
            rm --force $previous
            state-set focus off

            # a sunset during focus found the night light on already: its change is due now
            with-env {TOGGLES_QUIET: "1"} {
                try { toggle-run nightlight schedule "--since" ($begun | format date %+) } catch {|err|
                    print --stderr $"focus mode: the night light's schedule: ($err.msg)"
                }
            } | ignore
        }
    } $action --json=$json
}
