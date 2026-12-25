#!/usr/bin/env -S nu --no-config-file
# Hear the stream mix: stream-track inputs monitor, app-loopback mutes the per-app paths.

use std/assert
use lib.nu [switch-run state-get state-set state-clear failure-raise toggle-log-err]
use ../lib/proc.nu [succeeds]
use ../../configs/desktop/quickshell/config/plugins/bar/widgets/obs-status.nu [request obs-connect]

const STATE = "obs-listen"
const LISTEN_KEY = "dot.obs-listen"
const STREAM_TRACK = "1"
const MONITOR_NONE = "OBS_MONITORING_TYPE_NONE"
const MONITOR_AND_OUTPUT = "OBS_MONITORING_TYPE_MONITOR_AND_OUTPUT"
# a "<name> For Me" alert copy plays only here: shown while listen is off, hidden while on, so it is heard once
const FOR_ME_SUFFIX = " For Me"
const TRACK_NUMBER = '^[1-6]$'
const MONITORING_PREFIX = "OBS_MONITORING_TYPE_"
const LISTEN_VALUES = [on off]

def obs-socket []: nothing -> int {
    let socket = obs-connect
    assert ($socket != 0) "obs-socket: job 0 is this script, its requests would go to itself"
    if $socket == null { error make {msg: "obs-websocket disabled or refused the connection"} }
    $socket
}

# Live from OBS, never this script's memory.
def stream-track-inputs [socket: int]: nothing -> list<string> {
    assert ($STREAM_TRACK =~ $TRACK_NUMBER) $"stream-track-inputs: OBS mixes six tracks, there is no ($STREAM_TRACK)"
    request $socket GetInputList | get --optional inputs | default [] | get inputName | where {|name|
        (request $socket GetInputAudioTracks {inputName: $name}
            | default {} | get --optional inputAudioTracks | get --optional $STREAM_TRACK) == true
    }
}

# The "For Me" items in every scene shown when shown is true, hidden else.
def for-me-sync [socket: int, shown: bool]: nothing -> nothing {
    assert ($FOR_ME_SUFFIX | str starts-with " ") $"for-me-sync: ($FOR_ME_SUFFIX) would match inside a word"
    assert (($FOR_ME_SUFFIX | str trim) != "") "for-me-sync: every item would be a copy for me"
    let scenes = request $socket GetSceneList | get --optional scenes | default [] | get sceneName

    for scene in $scenes {
        let items = request $socket GetSceneItemList {sceneName: $scene} | get --optional sceneItems | default []
            | where {|i| ($i.sourceName | str ends-with $FOR_ME_SUFFIX) and $i.sceneItemEnabled != $shown }

        for item in $items {
            let set = {sceneName: $scene, sceneItemId: $item.sceneItemId, sceneItemEnabled: $shown}
            if (request $socket SetSceneItemEnabled $set) == null {
                print --stderr $"toggle-obs-listen: SetSceneItemEnabled\(($scene)/($item.sourceName)) rejected"
            }
        }
    }
}

# On, the stream-track inputs that do not monitor start to; off, every monitoring one stops.
def monitor-sync [socket: int, on: bool]: nothing -> nothing {
    assert ($MONITOR_AND_OUTPUT != $MONITOR_NONE) "monitor-sync: on and off are the same monitoring"
    assert ($MONITOR_NONE | str starts-with $MONITORING_PREFIX) $"monitor-sync: OBS knows no ($MONITOR_NONE)"
    assert ($MONITOR_AND_OUTPUT | str starts-with $MONITORING_PREFIX) $"monitor-sync: OBS knows no ($MONITOR_AND_OUTPUT)"
    # monitor only would drop the input from the stream
    assert ($MONITOR_AND_OUTPUT | str ends-with "_AND_OUTPUT") $"monitor-sync: ($MONITOR_AND_OUTPUT) takes the input off the stream"
    let type = if $on { $MONITOR_AND_OUTPUT } else { $MONITOR_NONE }
    for-me-sync $socket (not $on)

    let names = stream-track-inputs $socket | where {|name|
        let monitored = request $socket GetInputAudioMonitorType {inputName: $name} | get --optional monitorType | default $MONITOR_NONE
        ($monitored == $MONITOR_NONE) == $on
    }

    for name in $names {
        if (request $socket SetInputAudioMonitorType {inputName: $name, monitorType: $type}) == null {
            print --stderr $"toggle-obs-listen: SetInputAudioMonitorType\(($name)) rejected"
        }
    }
}

def listen-set [on: bool]: nothing -> nothing {
    assert ($LISTEN_KEY | str starts-with "dot.") $"listen-set: ($LISTEN_KEY) could be a key of pipewire's own"
    assert ($LISTEN_KEY !~ '\s') $"listen-set: pw-metadata reads ($LISTEN_KEY) as a key and its value"
    if $on {
        ^pw-metadata 0 $LISTEN_KEY 1 | complete | failure-raise pw-metadata
        state-set $STATE on
    } else {
        ^pw-metadata -d 0 $LISTEN_KEY | complete | failure-raise pw-metadata
        state-clear $STATE
    }

    assert ((state-get $STATE) == (if $on { "on" } else { "off" })) "listen-set: reconcile would undo this when OBS opens"

    # OBS closed: its monitors catch up through reconcile once the bar sees it connect
    if not (succeeds pgrep -x obs) { return }
    let socket = try { obs-socket } catch {|e| toggle-log-err $"monitors left as they were: ($e.msg)"; return }
    monitor-sync $socket $on
    job kill $socket
}

# A collection can carry monitor-and-output the toggle never set, which plays audio twice.
def reconcile []: nothing -> nothing {
    let state = state-get $STATE
    assert ($state in $LISTEN_VALUES) $"reconcile: listen is stored as ($state)"
    let on = $state == on
    let socket = obs-socket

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

    assert ($STATE not-in $LISTEN_VALUES) $"obs-listen: the state's name ($STATE) reads as its value"

    switch-run {
        label: "Hear OBS output"
        is-on: {|| (state-get $STATE) == on }
        on: {|| listen-set true }
        off: {|| listen-set false }
    } $action --json=$json
}
