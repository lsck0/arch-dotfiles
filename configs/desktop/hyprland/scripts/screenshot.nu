#!/usr/bin/env -S nu --no-config-file
# A capture goes to ~/pictures/screenshots and the clipboard; a success shows no toast, a failure says why.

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

def notify [body: string]: nothing -> nothing { action-notify $GLYPH $TITLE $body }

# grim into a file first: piping into wl-copy would set an empty clipboard when grim fails.
# frozen: freeze's job, ended once grim has read the frozen frame.
def screenshot-save [grim_args: list<string>, --frozen: int]: nothing -> nothing {
    let dir = $nu.home-dir | path join pictures screenshots
    mkdir $dir
    let file = $dir | path join $"(date now | format date '%Y-%m-%d_%H-%M-%S_%3f').png"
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
    let job = job spawn { ^hyprpicker -r -z -d | complete | ignore }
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
    job list | where id == $job | get --optional 0.pids | default [] | each {|pid| try { kill --signal 15 $pid } } | ignore
    wait-until $FREEZE_EXIT_WAIT $FREEZE_POLL { job list | where id == $job | is-empty } | ignore
    # job kill refuses a job that has exited: a hyprpicker that failed to start, took a click or took the TERM
    try { job kill $job }
    if (^pgrep -x hyprpicker | complete).exit_code != 0 { glob (xdg-path runtime $FREEZE_BUFFERS) | each { rm -f $in } | ignore }
}

def main []: nothing -> nothing {
    print -e "usage: screenshot.nu region|output|window"
    exit 1
}

def "main region" []: nothing -> nothing {
    let palette = palette-load | default $FALLBACK
    let bg = $palette.bg | str trim --left --char "#"
    let accent = $palette.c4 | str trim --left --char "#"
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
    screenshot-save [-g $"($window.at.0),($window.at.1) ($window.size.0)x($window.size.1)"]
}
