#!/usr/bin/env -S nu --no-config-file
use std/assert
use ../configs/core/wallust/scripts/palette.nu [ACCENT_RATIO contrast-floors hex-to-rgb is-light passes]

const THEMES = path self .
const WALLPAPERS = path self ../wallpapers
const SPECIAL_SLOTS = [background foreground cursor]
const COLOR_SLOTS_COUNT = 16
const HEX_COLOR = '^#[0-9a-fA-F]{6}$'

def hex-color [value: any]: nothing -> bool { ($value | describe) == "string" and ($value =~ $HEX_COLOR) }

# Every key the contrast checks and the wallpaper contract read, so a malformed theme is a problem, not a crash.
def schema-problems [name: string, spec: record]: nothing -> list<string> {
    let special = $SPECIAL_SLOTS | each { {group: special, slot: $in} }
    let slots = $special ++ (0..<$COLOR_SLOTS_COUNT | each { {group: colors, slot: $"color($in)"} })

    let slots_count = ($SPECIAL_SLOTS | length) + $COLOR_SLOTS_COUNT
    assert equal ($slots | uniq | length) $slots_count "schema-problems: a slot is checked twice, another not at all"
    $slots | each {|s|
        let v = $spec | get --optional $s.group | default {} | get --optional $s.slot
        if not (hex-color $v) { $"($name): ($s.group).($s.slot) ($v) is not a #rrggbb color" }
    } | compact
}

def contrast-problems [name: string, spec: record]: nothing -> list<string> {
    assert (hex-color $spec.special.background) $"contrast-problems: ($name) did not pass the schema"
    let bg = $spec.special.background | hex-to-rgb

    # the cursor is a non-text mark: WCAG's 3:1, the accents' floor
    let cursor = {slot: cursor, hex: $spec.special.cursor, ratio: $ACCENT_RATIO}

    let floors = contrast-floors ($bg | is-light)
    assert ($floors.slot | all { $in == foreground or $in in $spec.colors }) $"contrast-problems: ($name) lacks a slot of ($floors.slot)"
    $floors | each {|r|
        let hex = if $r.slot == foreground { $spec.special.foreground } else { $spec.colors | get $r.slot }
        {slot: $r.slot, hex: $hex, ratio: $r.ratio}
    } | append $cursor | each {|r|
        if not (passes ($r.hex | hex-to-rgb) $bg $r.ratio) { $"($name): ($r.slot) ($r.hex) below ($r.ratio):1 on ($spec.special.background)" }
    } | compact
}

# Each theme's wallpaper has a public copy in wallpapers/, and no two themes share one: a home without a record of the
# theme in effect takes the one naming its wallpaper (wallpaper.nu, `palette-kept`).
def wallpaper-problems [themes: list<record>]: nothing -> list<string> {
    assert ($WALLPAPERS | path exists) $"wallpaper-problems: no ($WALLPAPERS), every theme would be a problem"
    let missing = $themes | each {|t|
        let w = $t.spec.wallpaper?
        if ($w | describe) != "string" or ($w | is-empty) {
            $"($t.name): no wallpaper"
        } else if not ($WALLPAPERS | path join $w | path exists) {
            $"($t.name): wallpaper ($w) not in wallpapers/"
        }
    } | compact

    let dups = $themes | where {|t| ($t.spec.wallpaper? | describe) == "string" }
        | group-by {|t| $t.spec.wallpaper } | items {|w, g|
            if ($g | length) > 1 { $"wallpaper ($w) used by ($g | get name | str join ', ')" }
        } | compact

    [...$missing ...$dups]
}

def main [] {
    # the checks have to catch a broken theme before their silence says anything about mine
    assert not (hex-color "#12345") "a color a digit short passes"
    assert not (hex-color null) "a missing color passes"
    assert equal (schema-problems planted {} | length) 19 "an empty theme has not every slot missing"
    assert equal (wallpaper-problems [{name: planted, spec: {wallpaper: "no-such.png"}}] | length) 1 "a missing wallpaper passes"
    let themes = glob ($THEMES | path join "*.json") | each {|file|
        {name: ($file | path parse | get stem), spec: (open $file)}
    } | insert schema {|t| schema-problems $t.name $t.spec }

    assert ($themes | is-not-empty) $"no theme under ($THEMES)"
    assert equal ($themes.name | uniq --ignore-case) $themes.name "two themes differ only in case, dot theme takes either"
    let schema = $themes | get schema | flatten
    let wallpaper = wallpaper-problems $themes

    # contrast and pair read the color slots, so only themes with an intact schema are checked for them
    let good = $themes | where {|t| $t.schema | is-empty }

    let paired = $good | each {|t|
        {name: $t.name, pair: $t.spec.pair?, light: ($t.spec.special.background | hex-to-rgb | is-light)}
    }

    let contrast = $good | each {|t| contrast-problems $t.name $t.spec } | flatten

    let pairs = $paired | each {|t|
        let partner = $paired | where name == $t.pair | get --optional 0
        if $t.pair == null {
            $"($t.name): no pair"
        } else if $partner == null {
            $"($t.name): pair ($t.pair) is no theme"
        } else if $partner.light == $t.light {
            $"($t.name): pair ($t.pair) is the same mode"
        } else if $t.light and $partner.pair != $t.name {
            $"($t.name): pair ($t.pair) pairs with ($partner.pair) instead"
        }
    } | compact

    let problems = [...$schema ...$wallpaper ...$contrast ...$pairs]

    if ($problems | is-not-empty) {
        print --stderr ($problems | str join "\n")
        exit 1
    }
    print "themes.test: ok"
}
