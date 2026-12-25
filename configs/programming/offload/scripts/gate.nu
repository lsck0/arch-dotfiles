#!/usr/bin/env -S nu --no-config-file
# offload idle gate, login half: written on change only, since each write triggers offload-enforce.path in every manager

use std/assert
const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join configs desktop quickshell config plugins bar widgets obs-status.nu) [obs-connect request socket-close]
use ($REPO | path join configs programming offload scripts worker.nu) [GATE_DIR state-at save-atomic]

const GAMEMODE = [com.feralinteractive.GameMode /com/feralinteractive/GameMode com.feralinteractive.GameMode]
const TAG_GAMEMODE = 7
# while obs is away the next connect waits twice as long each miss, up to the max; connected, only its events wake the loop
const OBS_RETRY_MIN = 5sec
const OBS_RETRY_MAX = 60sec
const RESYNC = 5min

def gamemode-active []: nothing -> bool {
    assert equal ($GAMEMODE | length) 3 $"gate: busctl takes a service, an object and an interface, not ($GAMEMODE)"
    let got = do { ^busctl --user get-property ...$GAMEMODE ClientCount } | complete
    ($got.exit_code == 0) and (($got.stdout | str trim | split row " " | get --optional 1 | default "0") != "0")
}

def obs-active [socket: int]: nothing -> bool {
    assert ($socket > 0) "obs-active: job 0 is this script, not obs's socket"
    let stream = request $socket GetStreamStatus
    let record = request $socket GetRecordStatus
    if $stream == null or $record == null { error make {msg: "obs left a status unanswered"} }
    $stream.outputActive? == true or $record.outputActive? == true
}

def state-write [state: record]: nothing -> nothing {
    for field in [gamemode obs] {
        assert equal ($state | get $field | describe) bool $"gate: the worker reads a ($field) that is no bool as busy"
    }
    let uid = ^id -u | str trim
    assert ($uid =~ '^\d+$') $"gate: the worker looks for a file named by the uid, not ($uid)"

    $state | to json --raw | save-atomic (state-at $GATE_DIR | path join $"($uid).json")
}

def main []: nothing -> nothing {
    assert ($OBS_RETRY_MIN > 0sec) "gate: the obs retry would spin"
    assert ($OBS_RETRY_MIN < $OBS_RETRY_MAX) $"gate: the obs retry starts at ($OBS_RETRY_MIN), past its max"
    assert ($OBS_RETRY_MAX <= $RESYNC) $"gate: an obs retry of ($OBS_RETRY_MAX) would delay the gamemode resync"
    job spawn {
        ^gdbus monitor --session --dest ($GAMEMODE | first) | lines | each { {gamemode: true} | job send --tag $TAG_GAMEMODE 0 }
        | ignore
    }

    mut socket: any = null
    mut last: any = null
    # busctl runs at start, on a gamemode signal and once a RESYNC passed without one, never on an obs retry
    mut gamemode = gamemode-active
    mut gamemode_read = date now
    mut retry = $OBS_RETRY_MIN

    loop {
        if $socket == null {
            $socket = obs-connect
            if $socket != null { $retry = $OBS_RETRY_MIN }
        }
        let active = if $socket != null { try { obs-active $socket } catch { null } }

        if $active == null and $socket != null {
            socket-close $socket
            $socket = null
        }

        let state = {gamemode: $gamemode, obs: ($active == true)}

        if $state != $last {
            state-write $state
            $last = $state
        }

        let wait = if $socket == null { $retry } else { $RESYNC }
        if $socket == null { $retry = [($retry * 2) $OBS_RETRY_MAX] | math min }
        # obs is re-read on every wake: an obs event, obs closing ({op: null}, its socket job ended), a gamemode signal
        let message = try { job recv --timeout $wait } catch { null }
        let fields = if ($message | describe) =~ '^record' { $message | columns } else { [] }

        if "gamemode" in $fields or ((date now) - $gamemode_read) >= $RESYNC {
            $gamemode = gamemode-active
            $gamemode_read = date now
        }

        if "op" in $fields and $message.op == null {
            socket-close $socket
            $socket = null
        }
    }
}
