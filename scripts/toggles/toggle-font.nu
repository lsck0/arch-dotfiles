#!/usr/bin/env -S nu --no-config-file
# Saves font.json and reruns the current theme; nothing in the repo is rewritten.
use std/assert
use lib.nu [status-record status-print notify notify-failed cycle-next latest-run latest-superseded latest-want]
use ../../configs/core/wallust/scripts/font.nu [font-load font-save]
use ../../configs/core/wallust/scripts/wallpaper.nu [wallpaper-get wallpaper-set]

const UI_SIZE_MIN = 6
const SIZE_MIN = 1
const SIZE_MAX = 48
const SHORTLIST = [
    "Kode Mono" "Tektur" "0xProto Nerd Font" "JetBrainsMono Nerd Font" "FiraCode Nerd Font" "Hack Nerd Font"
    "CaskaydiaCove Nerd Font" "CommitMono Nerd Font" "JuliaMono"
]
const FONT_KEYS = [family size ui_size]
const OPTION_KEYS = [key label type value set doc]

def families-installed []: nothing -> list<string> {
    let families = ^fc-list : family | lines | split row "," | str trim | compact --empty | uniq | sort
    assert ($families | all { "," not-in $in }) "families-installed: a list of names passes for one family"
    assert ("" not-in $families) "families-installed: a font without a name can be picked"
    $families
}

def shortlist []: nothing -> list<string> {
    assert (($SHORTLIST | uniq | length) == ($SHORTLIST | length)) "shortlist: a family twice, a press would stop at it"
    assert ($SHORTLIST | all { ($in | str trim) == $in }) "shortlist: fontconfig's names have no space around them"
    let installed = families-installed
    $SHORTLIST | where $it in $installed
}

# The font a burst in flight aims at, else the saved one: each press changes it, so none is lost to the next.
def font-pending []: nothing -> record {
    let font = latest-want | if $in == null { font-load } else { $in | from json } | select family size ui_size
    assert ($font.family != "") "font-pending: the family is empty, every program would fall back to its own"
    assert ($font.size > 0) $"font-pending: a size of ($font.size)"
    assert ($font.ui_size > 0) $"font-pending: a ui size of ($font.ui_size)"
    $font
}

# Each press a latest-run of the whole font: a burst saves and themes once more, with its last press's font.
def font-set [changes: record, title: string, value: string]: nothing -> nothing {
    assert (($changes | columns | length) == 1) $"font-set: a press changes one thing, not ($changes | to nuon)"
    assert ($changes | columns | all { $in in $FONT_KEYS }) $"font-set: font.json has no ($changes | columns | str join ', ')"
    assert ($title != "") $"font-set: the toast for ($value) has no title"
    let font = font-pending | merge $changes | to json --raw
    assert ("\n" not-in $font) $"font-set: the press is stored as one line, not ($font)"
    latest-run $title $font _apply $title $value $font
}

# Saves the font and reruns the current theme; quickshell follows font.json live, nvim and firefox on their start.
def "main _apply" [title: string, value: string, font: string] {
    if (latest-superseded) { return }
    let wanted = $font | from json
    assert (($wanted | columns | sort) == ($FONT_KEYS | sort)) $"_apply: the press is the whole font, not ($font)"
    assert ($wanted.size in $SIZE_MIN..$SIZE_MAX) $"_apply: size ($wanted.size) is outside ($SIZE_MIN) to ($SIZE_MAX)"
    assert ($wanted.ui_size in $UI_SIZE_MIN..$SIZE_MAX) $"_apply: ui size ($wanted.ui_size) is outside ($UI_SIZE_MIN) to ($SIZE_MAX)"
    font-save $wanted
    assert ((font-load | select ...$FONT_KEYS) == ($wanted | select ...$FONT_KEYS)) $"_apply: font.json does not hold ($font)"
    let wallpaper = wallpaper-get

    if ($wallpaper | path exists) { wallpaper-set $wallpaper } else {
        print --stderr "no theme yet: the font applies with the first dot theme"
    }

    notify $title $value
}

def size-parse [size: string, min: int, max: int]: nothing -> int {
    assert ($min > 0) $"size-parse: ($min) lets a font vanish"
    assert ($min < $max) $"size-parse: no size is between ($min) and ($max)"
    if $size !~ '^[0-9]+$' or ($size | into int) not-in $min..$max {
        error make {msg: $"usage: toggle-font.nu set-size|set-ui-size <n>, n between ($min) and ($max)"}
    }

    $size | into int
}

def "main get" [--json] {
    let font = font-load
    assert ($font.size > 0) $"get: ($font.family) at ($font.size) pt"
    assert ($font.family != "") "get: the font has no family"
    status-print (status-record Font $font.family --text $"($font.family) ($font.size)") $json
}

def "main size" [] {
    let size = (font-load).size
    assert ($size > 0) $"main size: ($size) pt shows nothing"
    $size
}

def "main ui-size" [] {
    let size = (font-load).ui_size
    assert ($size > 0) $"main ui-size: ($size) pt shows nothing"
    $size
}

def "main list" [] { print (families-installed | str join "\n") }

def "main shortlist" [] {
    let families = shortlist
    assert (($families | length) <= ($SHORTLIST | length)) $"main shortlist: a family nobody listed in ($families | str join ', ')"
    print ($families | str join "\n")
}

# rows shaped like `dot set --json`, each with the verb that sets it, for the settings window
def "main options" [] {
    let font = font-load

    let rows = [
        {
            key: family, label: Family, type: string, choices: (families-installed), value: $font.family, set: set
            doc: "terminals and editors take its monospace partner"
        }
        {
            key: size, label: Size, type: int, min: $SIZE_MIN, max: $SIZE_MAX, value: $font.size, set: set-size
            doc: "terminals, editors and the shell"
        }
        {
            key: ui-size, label: "UI size", type: int, min: $UI_SIZE_MIN, max: $SIZE_MAX, value: $font.ui_size
            set: set-ui-size, doc: "gtk and qt apps, browsers, discord and spotify"
        }
    ]

    let sizes = $rows | where type == int
    assert (($rows.key | uniq | length) == ($rows | length)) $"options: a key twice in ($rows.key | str join ', ')"
    assert (($rows.set | uniq | length) == ($rows | length)) $"options: two rows share a verb: ($rows.set | str join ', ')"
    assert ($rows | all {|row| $OPTION_KEYS | all { $in in ($row | columns) } }) "options: the settings window misses a field"
    assert ($rows | all { $in.key == family or $in.set == $"set-($in.key)" }) "options: a row sets another one's size"
    assert ("choices" in ($rows | where key == family | first)) "options: a family typed free could name no installed font"
    assert (($rows | length) == ($FONT_KEYS | length)) "options: a font setting has no row"
    assert ($sizes | all { $in.min < $in.max }) "options: a slider without room"
    $rows | to json --raw
}

def "main set" [...family: string] {
    let family = $family | str join " "

    if ($family | is-empty) { error make {msg: "usage: toggle-font.nu set <family>"} }
    if $family not-in (families-installed) { error make {msg: $"no font family ($family) installed; toggle-font.nu list lists them"} }

    font-set {family: $family} Font $family
}

def "main set-size" [size: string] {
    let size = size-parse $size $SIZE_MIN $SIZE_MAX
    font-set {size: $size} "Font size" ($size | into string)
}

def "main set-ui-size" [size: string] {
    assert ($UI_SIZE_MIN >= $SIZE_MIN) $"set-ui-size: a ui of ($UI_SIZE_MIN) pt is below the ($SIZE_MIN) pt any font needs"
    let size = size-parse $size $UI_SIZE_MIN $SIZE_MAX
    font-set {ui_size: $size} "UI font size" ($size | into string)
}

def "main toggle" [] {
    let available = shortlist

    if ($available | is-empty) {
        notify-failed Font "no shortlist font installed"
        exit 1
    }

    let next = $available | cycle-next (font-pending).family
    assert ($next in $SHORTLIST) $"toggle: ($next) is not on the shortlist"
    font-set {family: $next} Font $next
}

# Font: get [--json], size, ui-size, list, shortlist, set <family>, set-size, set-ui-size, toggle (shortlist); bare: get
def main [] { main get }
