#!/usr/bin/env -S nu --no-config-file
# The recorder runs as a transient user unit, stopped with SIGINT so it finalizes the file.

use ../../quickshell/config/scripts/lib/shell.nu [SHELL_CONFIG action-ask action-notify shell-call]

const RECORDER = "gpu-screen-recorder"
const UNIT = "screen-record.service"
const SLICE = "background-graphical.slice"
const FPS = 60
const AUDIO = "default_output"
const TITLE = "Screen recording"
# the bar's recording indicator (quickshell Recording.qml)
const GLYPH = "\u{f044a}"
# the unit's ExecStopPost has no nu to run shell.nu's shell-call in, so it takes the same bounded call as argv
const IPC_TIMEOUT = "3s"

def notify [body: string]: nothing -> nothing { action-notify $GLYPH $TITLE $body }

def recording-active []: nothing -> bool { (^systemctl --user -q is-active $UNIT | complete).exit_code == 0 }

def recording-stop []: nothing -> nothing {
    # the unit's description is the file it writes
    let file = ^systemctl --user show -P Description $UNIT | str trim
    ^systemctl --user stop $UNIT
    let open = [xdg-open $file]
    let body = $"Saved ($file | str replace $nu.home-dir '~')"
    if (action-ask $GLYPH $TITLE $body {open: "Open"} --open $open) == "open" { ^uwsm-app -- ...$open }
}

def bar-ping []: nothing -> list<string> {
    [timeout $IPC_TIMEOUT quickshell ipc -p $SHELL_CONFIG call toggles changed record.nu]
}

def recording-file []: nothing -> path {
    let dir = $nu.home-dir | path join videos recordings
    mkdir $dir
    $dir | path join $"(date now | format date '%Y-%m-%d_%H-%M-%S').mp4"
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
    let ping = "-" + (bar-ping | str join ' ')
    let started = (^systemd-run --user --collect --unit $UNIT --slice $SLICE --description $file
        -p KillSignal=SIGINT -p OnFailure= -p SuccessExitStatus=SIGINT -p $"ExecStopPost=($ping)"
        $RECORDER -w portal -restore-portal-session yes -f $FPS -a $AUDIO -o $file) | complete

    if $started.exit_code != 0 { notify $"Could not start: ($started.stderr | str trim)"; return }

    # a shell that is down misses only this refresh; the indicator reads the unit again when it starts
    shell-call toggles changed record.nu | complete | ignore
    notify $"Recording to ($file), SUPER+ALT+Print stops"
}
