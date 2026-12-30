#!/usr/bin/env -S nu --no-config-file
# A recording holds sleep and idle in a unit of its own, and runs on without the lock; dpms calls leave the last one's state.

use std/assert
use checks.nu [stubs-save]

const RECORD = path self scripts/record.nu
const DPMS = path self scripts/dpms.nu

const RECORD_STUBS = {
    systemctl: 'exit 3'
    systemd-run: 'echo "$*" >> "$STUB_DIR/runs"
case "$*" in *systemd-inhibit*) echo "refused" >&2; exit 1 ;; esac'
    gpu-screen-recorder: 'exit 1'
    quickshell: 'exit 0'
    notify-send: 'echo "$*" >> "$STUB_DIR/toasts"'
}

# an off blocks at its second output until `go` is there
const DPMS_STUBS = {
    hyprctl: 'case "$*" in
*monitors*) echo "[{\"name\":\"A\",\"disabled\":false},{\"name\":\"B\",\"disabled\":false}]"; exit ;;
*off*A*) touch "$STUB_DIR/hung"; while [ ! -e "$STUB_DIR/go" ]; do sleep 0.02; done ;;
esac
echo "$*" >> "$STUB_DIR/calls"'
    quickshell: 'echo "shell $*" >> "$STUB_DIR/calls"'
}

def world-run [stubs: record, body: closure]: nothing -> nothing {
    let dir = mktemp --directory
    stubs-save ($dir | path join bin) $stubs --shebang "#!/bin/sh"
    let vars = {PATH: ($env.PATH | prepend ($dir | path join bin)), HOME: $dir, STUB_DIR: $dir, XDG_RUNTIME_DIR: $dir}
    let failure = try { with-env $vars { do $body $dir }; null } catch {|e| $e.rendered? | default $e.msg }
    rm --recursive --force $dir
    if $failure != null { error make {msg: $failure} }
}

def record-case [dir: path]: nothing -> nothing {
    let run = ^$nu.current-exe --no-config-file $RECORD | complete
    assert equal $run.exit_code 0 $"a refused lock ended the recording: ($run.stderr)"
    assert ($run.stderr =~ "may lock while recording: refused") $"the refused lock went unsaid: ($run.stderr)"
    assert (open --raw ($dir | path join toasts) | str contains "Recording to") "the recording was not announced"

    let runs = open --raw ($dir | path join runs) | lines
    assert equal ($runs | length) 2 $"one unit for the recorder, one for the lock: ($runs)"
    assert ($runs.0 !~ "systemd-inhibit" and $runs.0 =~ "KillSignal=SIGINT") $"the recorder stands behind the lock: ($runs.0)"
    assert ($runs.1 =~ "BindsTo=screen-record.service.*--what=sleep:idle") $"the lock outlives the recording: ($runs.1)"
}

def dpms-case [dir: path]: nothing -> nothing {
    let off = job spawn { ^$nu.current-exe --no-config-file $DPMS off | complete | job send 0 }
    let until = (date now) + 10sec
    while not ($dir | path join hung | path exists) {
        assert ((date now) < $until) "the off never reached its second output"
        sleep 20ms
    }
    let on = ^timeout 10 $nu.current-exe --no-config-file $DPMS on | complete
    assert equal $on.exit_code 0 $"a hung off keeps the screens dark: ($on.stderr)"
    touch ($dir | path join go)
    assert equal (job recv --timeout 10sec).exit_code 0 "the overtaken off failed"
    let calls = open --raw ($dir | path join calls) | lines
    assert equal ($calls | where $it =~ "^shell" | each { split row " " | last }) [on] $"the lock screen was told off after on: ($calls)"
}

def main [] {
    world-run $RECORD_STUBS {|dir| record-case $dir }
    world-run $DPMS_STUBS {|dir| dpms-case $dir }
}
