#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [switch-run root-run state-clear unit-active unit-exists]

# toggle-root's name for it
const SERVER = "vllm"
const SOCKET = "vllm.socket"
# gamemode-hook.nu's mark: what a game stopped comes back at its end, but not past an off of mine
const GAME_MARK = "gamemode-vllm"

# vLLM: get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    assert (($SOCKET | path parse).stem == $SERVER) $"vllm: it reads ($SOCKET) and switches ($SERVER)"
    assert (($SOCKET | path parse).extension == socket) $"vllm: with ($SOCKET) off the next request still starts it"

    # stopped by the game already, there is nothing left to switch off
    if $action == off and not (unit-active $SOCKET) { state-clear $GAME_MARK --volatile }

    switch-run {
        label: vLLM
        available: {|| unit-exists $SOCKET }
        is-on: {|| unit-active $SOCKET }
        missing: "vllm is not installed: dot apply sets it up through llm/vllm, on a ROCm GPU only"
        on: {|| root-run $SERVER on }
        off: {||
            root-run $SERVER off
            state-clear $GAME_MARK --volatile
        }
    } $action --json=$json
}
