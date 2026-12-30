#!/usr/bin/env -S nu --no-config-file
# The recorder runs as a transient user unit, stopped with SIGINT so it finalizes the file.

use std/assert
use ../../quickshell/config/scripts/lib/shell.nu [SHELL_CONFIG action-ask action-notify shell-call]

const RECORDER = "gpu-screen-recorder"
const UNIT = "screen-record.service"
const LOCK_UNIT = "screen-record-awake.service"
const SLICE = "background-graphical.slice"
const FPS = 60
const AUDIO = "default_output"
const TITLE = "Screen recording"
# the bar's recording indicator (quickshell Recording.qml)
const GLYPH = "\u{f044a}"
# the unit's ExecStopPost has no nu to run shell.nu's shell-call in, so it takes the same bounded call as argv
const IPC_TIMEOUT = "3s"

def notify [body: string]: nothing -> nothing {
    assert ($body != "") "record: a notification that says nothing"
    assert equal ($GLYPH | str length --grapheme-clusters) 1 "record: the glyph is one icon"
    action-notify $GLYPH $TITLE $body
}

def recording-active []: nothing -> bool { (^systemctl --user -q is-active $UNIT | complete).exit_code == 0 }

def recording-stop []: nothing -> nothing {
    # the unit's description is the file it writes
    let file = ^systemctl --user show -P Description $UNIT | str trim
    ^systemctl --user stop $UNIT
    assert (not (recording-active)) $"record: ($UNIT) runs on after its stop"
    let open = [xdg-open $file]
    let body = $"Saved ($file | str replace $nu.home-dir '~')"
    if (action-ask $GLYPH $TITLE $body {open: "Open"} --open $open) == "open" { ^uwsm-app -- ...$open }
}

# Keeps the screen and the machine awake for the recording, in a unit of its own that ends with the recorder's: a refused
# lock is a line in its journal, and the recorder still gets its SIGINT first hand.
def awake-hold []: nothing -> nothing {
    assert ($LOCK_UNIT != $UNIT) "record: the lock would replace the recorder"
    assert ($LOCK_UNIT | str ends-with ".service") $"record: ($LOCK_UNIT) is no service to run"
    let started = (^systemd-run --user --collect --unit $LOCK_UNIT --slice $SLICE -p $"BindsTo=($UNIT)" -p $"After=($UNIT)"
        -p OnFailure= systemd-inhibit --no-ask-password --what=sleep:idle --mode=block --who=record
        --why="screen recording" sleep infinity) | complete
    if $started.exit_code != 0 { print --stderr $"record: the screen may lock while recording: ($started.stderr | str trim)" }
}

def recording-file []: nothing -> path {
    let dir = $nu.home-dir | path join videos recordings
    mkdir $dir
    let file = $dir | path join $"(date now | format date '%Y-%m-%d_%H-%M-%S').mp4"
    assert (not ($file | path exists)) $"record: ($file) would be written over"
    assert equal ($file | path parse).extension mp4 $"record: the recorder picks its container by the name ($file)"
    $file
}

# Stops only, so the bar's stop button never starts a recording that ended a moment before the press.
def "main stop" []: nothing -> nothing {
    if (recording-active) { recording-stop }
}

def main []: nothing -> nothing {
    if (recording-active) { recording-stop; return }
    if (which $RECORDER | is-empty) { notify $"($RECORDER) is not installed \(creating/apps\)"; return }

    let file = recording-file

    # "-": a shell that is down never fails the unit; OnFailure= empty: a cancelled portal dialog is no failure
    let bar_ping = [timeout $IPC_TIMEOUT quickshell ipc -p $SHELL_CONFIG call toggles changed record.nu]
    assert ($bar_ping | all { $in !~ '\s' }) $"record: systemd splits ($bar_ping) at a blank"
    assert ($bar_ping | all { $in !~ '[%$]' }) $"record: systemd expands ($bar_ping)"
    assert ($SHELL_CONFIG | str starts-with "/") $"record: the unit runs in the home, not where ($SHELL_CONFIG) is"
    assert equal ($bar_ping | last) ($env.CURRENT_FILE | path basename) "record: the bar is told about another toggle"
    assert ($UNIT | str ends-with ".service") $"record: ($UNIT) is no service to run"
    assert ($SLICE | str ends-with ".slice") $"record: ($SLICE) is no slice"
    assert ($FPS > 0) $"record: ($FPS) frames per second"
    let ping = "-" + ($bar_ping | str join ' ')
    let started = (^systemd-run --user --collect --unit $UNIT --slice $SLICE --description $file
        -p KillSignal=SIGINT -p OnFailure= -p SuccessExitStatus=SIGINT -p $"ExecStopPost=($ping)"
        $RECORDER -w portal -restore-portal-session yes -f $FPS -a $AUDIO -o $file) | complete

    if $started.exit_code != 0 { notify $"Could not start: ($started.stderr | str trim)"; return }
    awake-hold

    # a shell that is down misses only this refresh; the indicator reads the unit again when it starts
    shell-call toggles changed record.nu | complete | ignore
    notify $"Recording to ($file), SUPER+ALT+Print stops"
}
