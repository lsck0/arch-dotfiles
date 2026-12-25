#!/usr/bin/env -S nu --no-config-file
# Text on a filled or tinted surface, in every theme: the slots' own floors (themes.test.nu) hold on the background only.

use std/assert
use scripts/editor.nu [editor-roles]
use scripts/palette.nu [
    ACCENT_RATIO TEXT_RATIO app-roles app-selection contrast dim-toward hex-to-rgb mix palette-from-wal passes
]

const THEMES = path self ../../../themes
const YAZI = path self config/templates/colors-yazi.toml
const TELEGRAM = path self config/templates/colors-telegram.tdesktop-palette

# telegram's icon or count and the circle it sits on
const TELEGRAM_PAIRS = [
    [text on];
    [trayCounterFg trayCounterBg]
    [historyFileInIconFg msgFileInBg]
    [historyFileInRadialFg msgFileInBg]
    [historyFileOutIconFg msgFileOutBg]
    [historyFileOutRadialFg msgFileOutBg]
]

# {fg, bg} of each template entry that sets both, as slot names of the template
def yazi-pairs []: nothing -> table {
    let pairs = open --raw $YAZI | lines
        | parse --regex '^(?<name>\w+)\s*= \{ fg = "\{\{(?<text>\w+)\}\}", bg = "\{\{(?<on>\w+)\}\}"'
        # a marker is a bar of one colour, no text
        | where not ($it.name | str starts-with marker_)
    assert ($pairs | is-not-empty) "no fg and bg pair read from colors-yazi.toml"
    assert ($pairs | all { $in.text != $in.on }) "an entry of colors-yazi.toml sets text on its own colour"
    $pairs
}

def telegram-pairs []: nothing -> table {
    let slots = open --raw $TELEGRAM | lines | parse --regex '^(?<key>\w+): \{\{(?<slot>\w+)\}\};' | transpose --header-row --as-record
    let gone = $TELEGRAM_PAIRS | each { values } | flatten | where $it not-in $slots
    assert ($gone | is-empty) $"colors-telegram sets no ($gone | str join ', ')"
    $TELEGRAM_PAIRS | each {|p| {name: $p.text, text: ($slots | get $p.text), on: ($slots | get $p.on)} }
}

def problems [file: path, templates: table]: nothing -> list<string> {
    assert ($templates | all { ($in.text | is-not-empty) and ($in.on | is-not-empty) }) "a template pair lacks a side"
    let p = open $file | palette-from-wal | reject light bg_conditioned | update cells { hex-to-rgb }
    # bg_alt: wallust's blend halves the way to its argument
    let slots = $p | rename --column {bg: background, fg: foreground} | rename --block { str replace --regex '^c(\d+)$' 'color$1' }
        | insert bg_alt (mix $p.bg $p.fg 0.125)

    let editor = $p | editor-roles $p.bg | reject light | update cells { hex-to-rgb }
    let tints = [selection search diff_add diff_delete diff_change diff_text diff_add_text diff_delete_text]
        | each {|on| {name: $"editor fg on ($on)", text: $editor.fg, on: ($editor | get $on), ratio: $TEXT_RATIO} }
    let fills = [error warn] | each {|on| {name: $"editor bg on ($on)", text: $editor.bg, on: ($editor | get $on), ratio: $TEXT_RATIO} }

    let roles = $p | app-roles
    let texts = [primary alt cool ok warn error]
        | each {|text| {name: $"app ($text)", text: ($roles | get $text), on: $roles.bg, ratio: $TEXT_RATIO} }
    let selection = $p.c4 | app-selection $p.fg
    assert (($selection | length) == 2) $"app-selection gave ($selection | length) colours, not a background and its text"

    let rows = [
        ...$tints ...$fills ...$texts
        {name: "app selection", text: $selection.1, on: $selection.0, ratio: $TEXT_RATIO}
        {name: "dimmed fg", text: ($p.fg | dim-toward $p.bg), on: $p.bg, ratio: $ACCENT_RATIO}
        ...($templates | each {|t| {name: $t.name, text: ($slots | get $t.text), on: ($slots | get $t.on), ratio: $ACCENT_RATIO} })
    ]

    $rows | where {|r| not (passes $r.text $r.on $r.ratio) }
        | each {|r| $"($file | path parse | get stem): ($r.name) ((contrast $r.text $r.on) | math round --precision 2):1, wants ($r.ratio)" }
}

def main [] {
    let templates = (yazi-pairs | select name text on) ++ (telegram-pairs)
    if ($templates | length) <= ($TELEGRAM_PAIRS | length) { error make {msg: "pairs.test: no fg and bg pair read from colors-yazi.toml"} }

    let failed = glob ($THEMES | path join *.json) | sort | par-each --keep-order {|file| problems $file $templates } | flatten
    assert (($THEMES | path join *.json | glob $in | length) > 1) $"no themes in ($THEMES)"
    if ($failed | is-not-empty) { error make {msg: $"pairs.test: \n($failed | str join "\n")"} }
}
