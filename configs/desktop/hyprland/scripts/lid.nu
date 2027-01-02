#!/usr/bin/env -S nu --no-config-file
# Docked lid closed: internal panel off so workspace 1 and the bar move to a visible screen. unplugged: a panel that was
# turned off beside an external screen comes back once the last one is gone.

use std/assert
use ../../../../scripts/lib/platform.nu [monitors-live INTERNAL_PANEL]

const LAYOUT = path self ../../../../scripts/toggles/toggle-monitor-scale.nu
const SELF = path self
# hyprland's stand-in while no screen is left
const FALLBACK = "FALLBACK"

def main [state?: string] {
    # a quick close and reopen starts two runs: one at a time, each reading the lid as it is now
    if $env.LID_LOCKED? == null {
        let lock = $env.XDG_RUNTIME_DIR | path join lid.lock
        with-env {LID_LOCKED: "1"} { ^flock $lock nu --no-config-file $SELF ...([$state] | compact) }
        return
    }

    let proc = glob /proc/acpi/button/lid/*/state
    let closed = if ($proc | is-empty) { $state == "closed" } else { $proc | any { open --raw $in | str contains "closed" } }
    # one failing call would leave the other panels as they are
    assert ($LAYOUT | path exists) $"lid: ($LAYOUT) moved, no panel can be switched"
    let monitors = monitors-live --all
    let internal = $monitors | where name =~ $INTERNAL_PANEL
    let external = $monitors | where name !~ $INTERNAL_PANEL and name != $FALLBACK and not $it.disabled
    assert (open --raw $LAYOUT | str contains 'def "main layout"') $"lid: ($LAYOUT) lost the verb that switches a panel"

    # projector only: the panel stays off while another external screen is on
    if $state == "unplugged" and ($external | is-not-empty) { return }

    for panel in $internal {
        if $closed and ($external | is-not-empty) and not $panel.disabled {
            ^nu --no-config-file $LAYOUT layout $panel.name off
        } else if not $closed and $panel.disabled {
            ^nu --no-config-file $LAYOUT layout $panel.name extend
        }
    }
}
