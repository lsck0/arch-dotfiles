#!/usr/bin/env -S nu --no-config-file
use lib.nu [switch-run root-run unit-active unit-exists]

# Ollama: get [--json], on, off, toggle (bare call); the socket switches too, or the next request starts it again.
def main [action: string = "toggle", --json] {
    switch-run {
        label: Ollama
        available: {|| unit-exists ollama.socket }
        is-on: {|| unit-active ollama.socket }
        missing: "ollama is not installed: dot apply sets it up through llm/ollama"
        on: {|| root-run ollama on }
        off: {|| root-run ollama off }
    } $action --json=$json
}
