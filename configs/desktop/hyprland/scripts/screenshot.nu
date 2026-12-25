#!/usr/bin/env -S nu --no-config-file
# A capture goes to ~/pictures/screenshots and the clipboard; a success shows no toast, a failure says why.

use std/assert
use ../../../../scripts/lib/proc.nu [wait-until]
use ../../../core/wallust/scripts/palette.nu [palette-load]
use ../../quickshell/config/scripts/lib/shell.nu [action-notify xdg-path]

const FALLBACK = {bg: "#0b0e14", c4: "#39bae6"}
const TITLE = "Screenshot"
const GLYPH = "\u{f0100}"
# hyprpicker -r -z -d shows the screen as it was, frozen under slurp, so menus and tooltips stay for the capture;
# -z and -d keep its zoom lens and colour preview at the cursor out of the frozen frame grim reads
const FREEZE_NAMESPACE = "hyprpicker"
const FREEZE_WAIT = 1sec
const FREEZE_POLL = 20ms
const FREEZE_EXIT_WAIT = 500ms
# hyprpicker's per-output shm buffers, a full frame each, in the runtime dir's tmpfs
const FREEZE_BUFFERS = ".hyprpicker_*"
# grim's png zlib level: its default 6 takes 1.3 s on a 4K output, 1 takes 0.25 s for a slightly larger file
const PNG_LEVEL = 1

def notify [body: string]: nothing -> nothing {
    assert ($body != "") "screenshot: a failure that says nothing"
    assert equal ($GLYPH | str length --grapheme-clusters) 1 "screenshot: the glyph is one icon"
    action-notify $GLYPH $TITLE $body
}

# grim into a file first: piping into wl-copy would set an empty clipboard when grim fails.
# frozen: freeze's job, ended once grim has read the frozen frame.
def screenshot-save [grim_args: list<string>, --frozen: int]: nothing -> nothing {
    assert (($grim_args | first) in [-g -o]) $"screenshot: grim takes a region or an output, not ($grim_args)"
    assert equal ($grim_args | length) 2 $"screenshot: one capture, not ($grim_args)"
    assert ($PNG_LEVEL in 0..9) $"screenshot: zlib has no level ($PNG_LEVEL)"
    let dir = $nu.home-dir | path join pictures screenshots
    mkdir $dir
    let file = $dir | path join $"(date now | format date '%Y-%m-%d_%H-%M-%S_%3f').png"
    assert (not ($file | path exists)) $"screenshot: ($file) would be written over"
    assert equal ($file | path parse).extension png $"screenshot: grim and the clipboard's type are png, not ($file)"
    let shot = ^grim -l $PNG_LEVEL ...$grim_args $file | complete
    unfreeze $frozen

    if $shot.exit_code != 0 or not ($file | path exists) or (ls $file | get 0.size) == 0b {
        rm -f $file
        notify $"Capture failed: ($shot.stderr | str trim | default --empty 'empty image')"
        return
    }

    open --raw $file | ^wl-copy --type image/png
}

# The frozen frame's job, null when hyprpicker never mapped: slurp then selects over the live screen.
def freeze []: nothing -> oneof<int, nothing> {
    assert ($FREEZE_POLL < $FREEZE_WAIT) $"screenshot: one look for the frozen frame in ($FREEZE_WAIT)"
    let job = job spawn { ^hyprpicker -r -z -d | complete | ignore }
    assert ($job > 0) "screenshot: the frozen frame belongs to the main thread, unfreeze would end this run"
    let mapped = wait-until $FREEZE_WAIT $FREEZE_POLL {
        ^hyprctl -j layers | from json | values | get levels | each { values | flatten } | flatten
        | any { $in.namespace == $FREEZE_NAMESPACE }
    }
    if $mapped { return $job }
    unfreeze $job
    null
}

# A TERM first: hyprpicker unlinks its buffers on a signal it catches, never on job kill's SIGKILL; what it still
# leaves goes once no hyprpicker runs.
def unfreeze [job: oneof<int, nothing>]: nothing -> nothing {
    if $job == null { return }
    assert ($FREEZE_POLL < $FREEZE_EXIT_WAIT) $"screenshot: hyprpicker gets one look in ($FREEZE_EXIT_WAIT) to unlink its buffers"
    assert ($FREEZE_BUFFERS !~ "/") $"screenshot: ($FREEZE_BUFFERS) is a name in the runtime dir"
    job list | where id == $job | get --optional 0.pids | default [] | each {|pid| try { kill --signal 15 $pid } } | ignore
    wait-until $FREEZE_EXIT_WAIT $FREEZE_POLL { job list | where id == $job | is-empty } | ignore
    # job kill refuses a job that has exited: a hyprpicker that failed to start, took a click or took the TERM
    try { job kill $job }
    assert ($job not-in (job list).id) $"screenshot: hyprpicker's job ($job) keeps the screen frozen"
    if (^pgrep -x hyprpicker | complete).exit_code != 0 {
        let buffers = glob (xdg-path runtime $FREEZE_BUFFERS)
        assert ($buffers | all { path basename | str starts-with ".hyprpicker_" }) $"screenshot: ($buffers) are not all hyprpicker's"
        $buffers | each { rm -f $in } | ignore
    }
}

def main []: nothing -> nothing {
    print --stderr "usage: screenshot.nu region|output|window"
    exit 1
}

def "main region" []: nothing -> nothing {
    let palette = palette-load | default $FALLBACK
    let bg = $palette.bg | str trim --left --char "#"
    let accent = $palette.c4 | str trim --left --char "#"
    # slurp would refuse a colour only once the screen is frozen
    assert ($bg =~ '^[0-9a-fA-F]{6}$') $"screenshot: slurp takes no background ($bg)"
    assert ($accent =~ '^[0-9a-fA-F]{6}$') $"screenshot: slurp takes no border ($accent)"
    let frozen = freeze

    let region = ^slurp -b $"($bg)99" -c $"($accent)ff" -s $"($accent)22" -w 2 | complete
    if $region.exit_code == 0 { screenshot-save [-g ($region.stdout | str trim)] --frozen $frozen; return }
    unfreeze $frozen
}

def "main output" []: nothing -> nothing {
    let output = ^hyprctl -j monitors | from json | where focused | get 0?.name
    if $output == null { notify "No focused output"; return }
    screenshot-save [-o $output]
}

def "main window" []: nothing -> nothing {
    let window = ^hyprctl -j activewindow | from json
    if $window.at? == null or $window.size? == null { notify "No active window"; return }
    let geometry = $"($window.at.0),($window.at.1) ($window.size.0)x($window.size.1)"
    assert ($geometry =~ '^-?\d+,-?\d+ \d+x\d+$') $"screenshot: grim reads no geometry in ($geometry)"
    screenshot-save [-g $geometry]
}
