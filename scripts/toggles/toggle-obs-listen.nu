#!/usr/bin/env -S nu --no-config-file
# Hear the stream mix: stream-track inputs monitor, app-loopback mutes the per-app paths.

use lib.nu [switch-run state-get state-set state-clear failure-raise toggle-log-err]
use ../lib/proc.nu [succeeds]
use ../../configs/desktop/quickshell/config/plugins/bar/widgets/obs-status.nu [request]
use ../../configs/desktop/quickshell/config/plugins/bar/widgets/obs-status.nu

const STATE = "obs-listen"
const LISTEN_KEY = "dot.obs-listen"
const STREAM_TRACK = "1"
const MONITOR_NONE = "OBS_MONITORING_TYPE_NONE"
const MONITOR_AND_OUTPUT = "OBS_MONITORING_TYPE_MONITOR_AND_OUTPUT"
# a "<name> For Me" alert copy plays only here: shown while listen is off, hidden while on, so it is heard once
const FOR_ME_SUFFIX = " For Me"

def obs-connect []: nothing -> int {
    let socket = obs-status obs-connect
    if $socket == null { error make {msg: "obs-websocket disabled or refused the connection"} }
    $socket
}

# Live from OBS, never this script's memory.
def stream-track-inputs [socket: int]: nothing -> list<string> {
    request $socket GetInputList | get --optional inputs | default [] | get inputName | where {|name|
        (request $socket GetInputAudioTracks {inputName: $name}
            | default {} | get --optional inputAudioTracks | get --optional $STREAM_TRACK) == true
    }
}

# The "For Me" items in every scene shown when shown is true, hidden else.
def for-me-sync [socket: int, shown: bool]: nothing -> nothing {
    let scenes = request $socket GetSceneList | get --optional scenes | default [] | get sceneName

    for scene in $scenes {
        let items = request $socket GetSceneItemList {sceneName: $scene} | get --optional sceneItems | default []
            | where {|i| ($i.sourceName | str ends-with $FOR_ME_SUFFIX) and $i.sceneItemEnabled != $shown }

        for item in $items {
            let set = {sceneName: $scene, sceneItemId: $item.sceneItemId, sceneItemEnabled: $shown}
            if (request $socket SetSceneItemEnabled $set) == null {
                print -e $"toggle-obs-listen: SetSceneItemEnabled\(($scene)/($item.sourceName)) rejected"
            }
        }
    }
}

# On, the stream-track inputs that do not monitor start to; off, every monitoring one stops.
def monitor-sync [socket: int, on: bool]: nothing -> nothing {
    let type = if $on { $MONITOR_AND_OUTPUT } else { $MONITOR_NONE }
    for-me-sync $socket (not $on)

    let names = stream-track-inputs $socket | where {|name|
        let monitored = request $socket GetInputAudioMonitorType {inputName: $name} | get --optional monitorType | default $MONITOR_NONE
        ($monitored == $MONITOR_NONE) == $on
    }

    for name in $names {
        if (request $socket SetInputAudioMonitorType {inputName: $name, monitorType: $type}) == null {
            print -e $"toggle-obs-listen: SetInputAudioMonitorType\(($name)) rejected"
        }
    }
}

def listen-set [on: bool]: nothing -> nothing {
    if $on {
        ^pw-metadata 0 $LISTEN_KEY 1 | complete | failure-raise pw-metadata
        state-set $STATE on
    } else {
        ^pw-metadata -d 0 $LISTEN_KEY | complete | failure-raise pw-metadata
        state-clear $STATE
    }

    # OBS closed: its monitors catch up through reconcile once the bar sees it connect
    if not (succeeds pgrep -x obs) { return }
    let socket = try { obs-connect } catch {|e| toggle-log-err $"monitors left as they were: ($e.msg)"; return }
    monitor-sync $socket $on
    job kill $socket
}

# A collection can carry monitor-and-output the toggle never set, which plays audio twice.
def reconcile []: nothing -> nothing {
    let on = (state-get $STATE) == on
    let socket = obs-connect

    monitor-sync $socket $on
    if $on { ^pw-metadata 0 $LISTEN_KEY 1 | complete | failure-raise pw-metadata }
    job kill $socket
}

# Hear OBS output: get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    if $action == reconcile {
        reconcile
        return
    }

    switch-run {
        label: "Hear OBS output"
        is-on: {|| (state-get $STATE) == on }
        on: {|| listen-set true }
        off: {|| listen-set false }
    } $action --json=$json
}
