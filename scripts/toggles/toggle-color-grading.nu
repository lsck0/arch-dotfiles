#!/usr/bin/env -S nu --no-config-file
use lib.nu [notify notify-failed cycle-next status-record status-print failure-raise]

const GRADING = path self ../../configs/desktop/color-grading/scripts/color-grading.py

def grading []: nothing -> record { ^$GRADING status | from json }

def apply [preset: string]: nothing -> nothing {
    try { ^$GRADING set preset $preset | complete | failure-raise color-grading } catch {|err|
        notify-failed "Color grading" $err.msg --to $preset
        exit 1
    }
    notify "Color grading" (grading | get presets | where name == $preset | get label.0)
}

def "main get" [--json] {
    let status = grading
    let text = $status.presets | where name == $status.preset | get label.0? | default ($status.preset | str capitalize)
    let states = [off] | append ($status.presets.name | where $it != off)
    status-print (status-record "Color grading" $status.preset --text $text --states $states) $json
}

def "main list" [] { print (grading | get presets.name | str join "\n") }

def "main on" [] { apply default }
def "main off" [] { apply off }
def "main set" [preset: string] { apply $preset }
def "main toggle" [] { let status = grading; apply ($status.presets.name | cycle-next $status.preset) }

# Color grading: get [--json], list, set <preset>, on (default preset), off, toggle (next preset; bare call).
def main [] { main toggle }
