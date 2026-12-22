#!/usr/bin/env -S nu --no-config-file
use lib.nu [notify notify-failed cycle-next status-record status-print failure-raise latest-run latest-superseded latest-want]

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

# Each press a latest-run: a burst ends on the preset its last press picked.
def preset-set [preset: string]: nothing -> nothing { latest-run "Color grading" $preset _apply $preset }

def "main _apply" [preset: string] { if not (latest-superseded) { apply $preset } }

def "main on" [] { preset-set (grading | get default) }
def "main off" [] { preset-set off }
def "main set" [preset: string] { preset-set $preset }
def "main toggle" [] { let status = grading; preset-set ($status.presets.name | cycle-next (latest-want | default $status.preset)) }

# Color grading: get [--json], list, set <preset>, on (default preset), off, toggle (next preset; bare call).
def main [] { main toggle }
