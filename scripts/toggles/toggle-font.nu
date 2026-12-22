#!/usr/bin/env -S nu --no-config-file
# Saves font.json and reruns the current theme; nothing in the repo is rewritten.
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

def families-installed []: nothing -> list<string> {
    ^fc-list : family | lines | split row "," | str trim | compact --empty | uniq | sort
}

def shortlist []: nothing -> list<string> { let installed = families-installed; $SHORTLIST | where $it in $installed }

# The font a burst in flight aims at, else the saved one: each press changes it, so none is lost to the next.
def font-pending []: nothing -> record {
    latest-want | if $in == null { font-load } else { $in | from json } | select family size ui_size
}

# Each press a latest-run of the whole font: a burst saves and themes once more, with its last press's font.
def font-set [changes: record, title: string, value: string]: nothing -> nothing {
    let font = font-pending | merge $changes | to json --raw
    latest-run $title $font _apply $title $value $font
}

# Saves the font and reruns the current theme; quickshell follows font.json live, nvim and firefox on their start.
def "main _apply" [title: string, value: string, font: string] {
    if (latest-superseded) { return }
    font-save ($font | from json)
    let wallpaper = wallpaper-get

    if ($wallpaper | path exists) { wallpaper-set $wallpaper } else {
        print -e "no theme yet: the font applies with the first dot theme"
    }

    notify $title $value
}

def size-parse [size: string, min: int, max: int]: nothing -> int {
    if $size !~ '^[0-9]+$' or ($size | into int) not-in $min..$max {
        error make {msg: $"usage: toggle-font.nu set-size|set-ui-size <n>, n between ($min) and ($max)"}
    }

    $size | into int
}

def "main get" [--json] {
    let font = font-load
    status-print (status-record Font $font.family --text $"($font.family) ($font.size)") $json
}

def "main size" [] { (font-load).size }
def "main ui-size" [] { (font-load).ui_size }
def "main list" [] { print (families-installed | str join "\n") }
def "main shortlist" [] { print (shortlist | str join "\n") }

# rows shaped like `dot set --json`, each with the verb that sets it, for the settings window
def "main options" [] {
    let font = font-load

    [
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
    ] | to json --raw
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
    font-set {family: $next} Font $next
}

# Font: get [--json], size, ui-size, list, shortlist, set <family>, set-size, set-ui-size, toggle (shortlist); bare: get
def main [] { main get }
