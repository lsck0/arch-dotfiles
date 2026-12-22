#!/usr/bin/env -S nu --no-config-file
# A capture goes to ~/pictures/screenshots and the clipboard, then a toast with its thumbnail offers Edit and Open
# until it closes; the next capture closes it first, so no screenshot catches the toast of the one before.

use ../../../../scripts/lib/proc.nu [wait-until]
use ../../../core/wallust/scripts/palette.nu [palette-load]
use ../../quickshell/config/scripts/lib/shell.nu [action-ask action-notify xdg-path]

const FALLBACK = {bg: "#0b0e14", c4: "#39bae6"}
const TITLE = "Screenshot"
const GLYPH = "\u{f0100}"
const EDITOR = "satty"
# hyprpicker -r -z -d shows the screen as it was, frozen under slurp, so menus and tooltips stay for the capture;
# -z and -d keep its zoom lens and colour preview at the cursor out of the frozen frame grim reads
const FREEZE_NAMESPACE = "hyprpicker"
const FREEZE_WAIT = 1sec
const FREEZE_POLL = 20ms
const FREEZE_EXIT_WAIT = 500ms
# hyprpicker's per-output shm buffers, a full frame each, in the runtime dir's tmpfs
const FREEZE_BUFFERS = ".hyprpicker_*"
# quickshell's Style.motion.exit plus a frame: the closed toast's fade out
const TOAST_EXIT = 220ms

def notify [body: string]: nothing -> nothing { action-notify $GLYPH $TITLE $body }

# "<toast id> <pid>" of the toast shown, while its capture waits on it
def toast-file []: nothing -> path { xdg-path runtime screenshot-toast }

def toast-close []: nothing -> nothing {
    let file = toast-file
    if not ($file | path exists) { return }
    let id = open $file | split words | first
    rm -f $file
    (^busctl --user call org.freedesktop.Notifications /org/freedesktop/Notifications
        org.freedesktop.Notifications CloseNotification u $id) | complete | ignore
    sleep $TOAST_EXIT
}

def toast-show [file: path]: nothing -> nothing {
    let open = [xdg-open $file]
    let actions = (if (which $EDITOR | is-empty) { {} } else { {edit: "Edit"} }) | insert open "Open"
    let toast_file = toast-file
    let body = $file | str replace $nu.home-dir "~"
    let chosen = (action-ask $GLYPH $TITLE $body $actions --image $file --open $open
        --on-shown {|id| $"($id) ($nu.pid)" | save -f $toast_file })

    # unless a later capture closed this toast and took the file over
    let owner = if ($toast_file | path exists) { open $toast_file | split words | last }
    if $owner == ($nu.pid | into string) { rm -f $toast_file }

    match $chosen {
        edit => { ^uwsm-app -- $EDITOR --filename $file --output-filename $file }
        open => { ^uwsm-app -- ...$open }
        _ => {}
    }
}

# grim into a file first: piping into wl-copy would set an empty clipboard when grim fails.
# frozen: freeze's job, ended once grim has read the frozen frame.
def screenshot-save [grim_args: list<string>, --frozen: int]: nothing -> nothing {
    let dir = $nu.home-dir | path join pictures screenshots
    mkdir $dir
    let file = $dir | path join $"(date now | format date '%Y-%m-%d_%H-%M-%S_%3f').png"
    let shot = ^grim ...$grim_args $file | complete
    unfreeze $frozen

    if $shot.exit_code != 0 or not ($file | path exists) or (ls $file | get 0.size) == 0b {
        rm -f $file
        notify $"Capture failed: ($shot.stderr | str trim | default --empty 'empty image')"
        return
    }

    open --raw $file | ^wl-copy --type image/png
    toast-show $file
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
    toast-close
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
    toast-close
    screenshot-save [-o $output]
}

def "main window" []: nothing -> nothing {
    let window = ^hyprctl -j activewindow | from json
    if $window.at? == null or $window.size? == null { notify "No active window"; return }
    toast-close
    screenshot-save [-g $"($window.at.0),($window.at.1) ($window.size.0)x($window.size.1)"]
}
