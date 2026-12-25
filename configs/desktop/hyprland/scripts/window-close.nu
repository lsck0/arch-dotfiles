#!/usr/bin/env -S nu --no-config-file

use std/assert

# games inside gamescope ignore a close request (Median XL saves only through its own menu), so that window is killed
const FORCE_CLASSES = [gamescope]
const TERM_GRACE = 2sec

# the pid exiting between the check and the signal is the goal reached, not a failure
def signal-send [signal: string, pid: int]: nothing -> nothing {
    assert ($signal in [TERM KILL]) $"window-close: ($signal) closes nothing"
    # kill reads 0 as the own group and -1 as every process
    if $pid <= 1 { error make {msg: $"window-close: hyprland names ($pid) as the window's pid"} }
    let sent = ^kill $"-($signal)" $pid | complete
    if $sent.exit_code != 0 and ($sent.stderr !~ "No such process") { error make {msg: ($sent.stderr | str trim)} }
}

def main [] {
    let window = ^hyprctl -j activewindow | from json
    if ($window | is-empty) { return }

    if $window.class not-in $FORCE_CLASSES {
        ^hyprctl dispatch "hl.dsp.window.close()" | ignore
        return
    }

    assert ($TERM_GRACE > 0sec) "window-close: the kill would arrive with the request to end"
    signal-send TERM $window.pid
    sleep $TERM_GRACE
    if ($"/proc/($window.pid)" | path exists) { signal-send KILL $window.pid }
}
