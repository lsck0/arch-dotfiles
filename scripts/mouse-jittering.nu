#!/usr/bin/env -S nu --no-config-file

use std/assert
const SCRIPTS = path self | path expand | path dirname
use ($SCRIPTS | path join lib state.nu) [unit-active]

const STEP_DELAY = 40ms
const STEPS = 12
const USER_MOVE_PX = 30
const PAUSE_MIN_MS = 200
const FULL_TURN_RAD = 6.283185
const MOVE_TIME_MAX = 1sec
# rounding a target to whole pixels moves it by less
const ROUNDING_PX = 1

def cursor []: nothing -> record {
    ^hyprctl cursorpos | split row "," | each { str trim | into int } | {x: $in.0, y: $in.1}
}

def nudge [dx: int, dy: int]: nothing -> nothing {
    if $dx != 0 or $dy != 0 { ^ydotool mousemove -x $dx -y $dy | ignore }
}

def glide [target: record]: nothing -> record {
    assert (($target.x | describe) == int) $"glide: x is ($target.x), no whole pixel"
    assert (($target.y | describe) == int) $"glide: y is ($target.y), no whole pixel"
    for i in 1..$STEPS {
        let now = cursor
        let left = $STEPS - $i + 1
        nudge (($target.x - $now.x) / $left | math round) (($target.y - $now.y) / $left | math round)
        sleep $STEP_DELAY
    }

    let now = cursor
    nudge ($target.x - $now.x) ($target.y - $now.y)
    cursor
}

# Jitter the mouse randomly around where it is now, within --radius logical pixels, until ctrl+c.
def main [
    --radius: int = 55  # logical pixels; about 1.5 cm at 4K and scale 1.67
    --pause: duration = 1500ms  # longest rest between moves
]: nothing -> nothing {
    assert ($STEPS >= 1) $"mouse-jittering: ($STEPS) steps glide nowhere, the pointer jumps"
    assert ($STEPS * $STEP_DELAY < $MOVE_TIME_MAX) $"mouse-jittering: a move takes ($STEPS * $STEP_DELAY)"
    assert ($USER_MOVE_PX > $ROUNDING_PX) $"mouse-jittering: its own rounding reads as my move past ($USER_MOVE_PX) px"
    assert (($FULL_TURN_RAD | math cos) > 0.999) $"mouse-jittering: ($FULL_TURN_RAD) rad is no full turn"

    # stopped on exit only when this run started it
    let started = not (unit-active --user ydotool)
    if $started { ^systemctl --user start ydotool }
    try {
        mut centre = cursor
        mut last = $centre
        loop {
            let now = cursor

            if (($now.x - $last.x) | math abs) > $USER_MOVE_PX or (($now.y - $last.y) | math abs) > $USER_MOVE_PX {
                $centre = $now
            }

            let angle = random float 0..$FULL_TURN_RAD
            let distance = random float 0..($radius | into float)
            let target = {
                x: ($centre.x + ($angle | math cos) * $distance | math round)
                y: ($centre.y + ($angle | math sin) * $distance | math round)
            }

            let away_px = ($target.x - $centre.x) ** 2 + ($target.y - $centre.y) ** 2 | math sqrt
            assert ($away_px <= $radius + $ROUNDING_PX) $"mouse-jittering: ($away_px) px off the centre, at most ($radius)"
            $last = glide $target
            # a --pause under PAUSE_MIN_MS would make a descending range
            let pause_max_ms = [$PAUSE_MIN_MS ($pause / 1ms | into int)] | math max
            assert ($pause_max_ms * 1ms >= $STEP_DELAY) $"mouse-jittering: a rest of ($pause_max_ms) ms is shorter than one step"
            sleep (random int $PAUSE_MIN_MS..$pause_max_ms | into duration --unit ms)
        }
    } finally {
        if $started { ^systemctl --user stop ydotool }
    }
}
