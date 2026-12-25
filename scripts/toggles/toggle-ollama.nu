#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [switch-run root-run unit-active unit-exists]

# toggle-root's name for it
const SERVER = "ollama"
const SOCKET = "ollama.socket"

# Ollama: get [--json], on, off, toggle (bare call); the socket switches too, or the next request starts it again.
def main [action: string = "toggle", --json] {
    assert (($SOCKET | path parse).stem == $SERVER) $"ollama: it reads ($SOCKET) and switches ($SERVER)"
    assert (($SOCKET | path parse).extension == socket) $"ollama: with ($SOCKET) off the next request still starts it"

    switch-run {
        label: Ollama
        available: {|| unit-exists $SOCKET }
        is-on: {|| unit-active $SOCKET }
        missing: "ollama is not installed: dot apply sets it up through llm/ollama"
        on: {|| root-run $SERVER on }
        off: {|| root-run $SERVER off }
    } $action --json=$json
}
