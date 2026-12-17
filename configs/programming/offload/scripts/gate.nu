#!/usr/bin/env -S nu --no-config-file
# offload idle gate, login half: written on change only, since each write triggers offload-enforce.path in every manager

const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join configs desktop quickshell config plugins bar widgets obs-status.nu) [config-read socket-open socket-identify request]
use ($REPO | path join configs programming offload scripts worker.nu) [state-at save-atomic]

const GATE_DIR = "/run/offload/gate"
const GAMEMODE = [com.feralinteractive.GameMode /com/feralinteractive/GameMode com.feralinteractive.GameMode]
const TAG_GAMEMODE = 7
# while obs is away the next connect waits twice as long each miss, up to the max; connected, only its events wake the loop
const OBS_RETRY_MIN = 5sec
const OBS_RETRY_MAX = 60sec
const RESYNC = 5min

def gamemode-active []: nothing -> bool {
    let got = do { ^busctl --user get-property ...$GAMEMODE ClientCount } | complete
    ($got.exit_code == 0) and (($got.stdout | str trim | split row " " | get --optional 1 | default "0") != "0")
}

def obs-active [socket: int]: nothing -> bool {
    let stream = request $socket GetStreamStatus
    let record = request $socket GetRecordStatus
    if $stream == null or $record == null { error make {msg: "obs left a status unanswered"} }
    $stream.outputActive? == true or $record.outputActive? == true
}

def obs-connect []: nothing -> any {
    let config = config-read
    if $config == null { return null }
    let socket = socket-open $config.port
    try { socket-identify $socket $config.password; $socket } catch { try { job kill $socket }; null }
}

def state-write [state: record]: nothing -> nothing {
    $state | to json --raw | save-atomic (state-at $GATE_DIR | path join $"(^id -u | str trim).json")
}

def main []: nothing -> nothing {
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
            try { job kill $socket }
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
            try { job kill $socket }
            $socket = null
        }
    }
}
