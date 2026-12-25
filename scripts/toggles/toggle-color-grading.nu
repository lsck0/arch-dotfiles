#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [notify notify-failed cycle-next status-record status-print failure-raise latest-run latest-superseded latest-want]

const GRADING = path self ../../configs/desktop/color-grading/scripts/color-grading.py

# the preset that grades nothing: the resting state
const OFF = "off"
# what status-record says of a toggle it cannot read
const STATES_RESERVED = [error none]
# a preset is one word of an argv and one line of a list
const PRESET_NAME = '^[a-z0-9][a-z0-9-]*$'

def grading []: nothing -> record {
    assert ($GRADING | path exists) $"grading: ($GRADING) moved, this toggle still calls it there"
    let status = ^$GRADING status | from json
    assert ("presets" in $status) "grading: the reply lists no presets"
    assert ($status.presets | is-not-empty) "grading: the list of presets is empty"
    let names = $status.presets.name
    assert ("preset" in $status) "grading: the reply does not say what is on"
    assert ($names | all { $in =~ $PRESET_NAME }) $"grading: a preset name that is no single word: ($names | str join ', ')"
    assert (($names | uniq | length) == ($names | length)) $"grading: a preset twice in ($names | str join ', ')"
    assert ($OFF in $names) $"grading: nothing turns it off: ($names | str join ', ')"
    assert ($names | all { $in not-in $STATES_RESERVED }) $"grading: a preset reads as a broken toggle: ($names | str join ', ')"
    assert ($status.presets.label | all { $in != "" }) "grading: a preset without a label"
    assert ($status.presets.label | all { $in !~ "\n" }) "grading: a label breaks the menu's row"
    assert ("default" in $status) "grading: the reply names no preset for on"
    assert (($status.presets.label | uniq | length) == ($names | length)) "grading: two presets read the same"
    assert ($status.default in $names) $"grading: the default ($status.default) is no preset"
    assert ($status.default != $OFF) "grading: on would turn it off"
    $status
}

def apply [preset: string]: nothing -> nothing {
    try { ^$GRADING set preset $preset | complete | failure-raise color-grading } catch {|err|
        notify-failed "Color grading" $err.msg --to $preset
        exit 1
    }
    let labels = grading | get presets | where name == $preset | get label
    assert (($labels | length) == 1) $"apply: ($preset) was set, status lists it ($labels | length) times"
    notify "Color grading" $labels.0
}

def "main get" [--json] {
    let status = grading
    let text = $status.presets | where name == $status.preset | get label.0? | default ($status.preset | str capitalize)
    let known = $status.preset in $status.presets.name
    assert ($text != "") $"get: ($status.preset) shows as nothing"
    assert ($known or $text != $status.preset) $"get: ($status.preset) is no preset and reads as one"
    let states = [off] | append ($status.presets.name | where $it != off)
    assert ($states.0 == $OFF) $"get: ($states.0) is listed as the resting state"
    assert (($states | length) == ($status.presets | length)) $"get: ($status.presets | length) presets make ($states | length) states"
    status-print (status-record "Color grading" $status.preset --text $text --states $states) $json
}

def "main list" [] { print (grading | get presets.name | str join "\n") }

# Each press a latest-run: a burst ends on the preset its last press picked.
def preset-set [preset: string]: nothing -> nothing { latest-run "Color grading" $preset _apply $preset }

def "main _apply" [preset: string] { if not (latest-superseded) { apply $preset } }

def "main on" [] { preset-set (grading | get default) }
def "main off" [] { preset-set $OFF }
def "main set" [preset: string] { preset-set $preset }
def "main toggle" [] {
    let status = grading
    assert (($status.presets | length) >= 2) "toggle: a press has no other preset to go to"
    let next = $status.presets.name | cycle-next (latest-want | default $status.preset)
    assert ($next in $status.presets.name) $"toggle: ($next) is no preset"
    assert ($next =~ $PRESET_NAME) $"toggle: ($next) would not survive as one argument"
    preset-set $next
}

# Color grading: get [--json], list, set <preset>, on (default preset), off, toggle (next preset; bare call).
def main [] { main toggle }
