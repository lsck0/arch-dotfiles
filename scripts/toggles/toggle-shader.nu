#!/usr/bin/env -S nu --no-config-file
# Each .frag carries @label, @doc, @cost (scanout: no direct scanout, frame: also a redraw every frame), and optional
# @variants, @tool (folded under the Display panel's tools) and @themed (the theme's colours replace its own).

use lib.nu [
    status-record status-print notify notify-failed state-get state-set session-state-get session-state-set shell-call
    hyprland-instance latest-run latest-superseded latest-want
]
use ../lib/state.nu [xdg save-atomic]

const DAMAGE_FULL = 2
const DAMAGE_NONE = 0
const COSTS = [scanout frame]
# an accessibility aid, not an effect: power saver keeps it
const SAVER_KEEPS = "colorblind-correction"

def shader-dir []: nothing -> path { xdg config hypr shaders }
def render-dir []: nothing -> path { xdg runtime shaders }

def shaders []: nothing -> table {
    glob (shader-dir | path join *.frag) | sort | each {|file|
        let meta = open --raw $file | lines | parse --regex '^// @(?<key>\w+) ?(?<value>.*)$'
        let name = $file | path parse | get stem
        let cost = $meta | where key == cost | get value.0? | default ""
        if $cost not-in $COSTS { error make {msg: $"($name).frag: @cost is one of ($COSTS | str join ', '), not '($cost)'"} }

        {
            name: $name
            label: ($meta | where key == label | get value.0? | default "")
            doc: ($meta | where key == doc | get value.0? | default "")
            cost: $cost
            variants: ($meta | where key == variants | get value.0? | default "" | split row " " | compact --empty)
            tool: ("tool" in $meta.key)
            themed: ("themed" in $meta.key)
        }
    }
}

def entries [shaders: table]: nothing -> list<string> {
    $shaders | each {|s| if ($s.variants | is-empty) { [$s.name] } else { $s.variants | each { $"($s.name):($in)" } } }
        | flatten
}

def entry-parse [entry: string, shaders: table]: nothing -> string {
    if $entry == off { return "off" }

    let first = $shaders | where name == $entry | get variants.0?.0?
    let entry = if $first == null { $entry } else { $"($entry):($first)" }

    if $entry not-in (entries $shaders) {
        error make {msg: $"no shader '($entry)'; toggle-shader.nu list lists them"}
    }
    $entry
}

def current []: nothing -> string {
    let path = ^hyprctl getoption decoration:screen_shader -j | from json | get str

    if $path in ["" "[[EMPTY]]"] {
        "off"
    } else if ($path | path dirname) == (render-dir) and ($path ends-with ".frag") {
        $path | path parse | get stem | str replace "@" ":"
    } else {
        "custom"
    }
}

def entry-label [entry: string, shaders: table]: nothing -> string {
    let parts = $entry | split row ":"
    let label = $shaders | where name == $parts.0 | get label.0
    if ($parts | length) == 1 { $label } else { $"($label): ($parts.1 | str capitalize)" }
}

def theme-constants []: nothing -> record {
    try {
        let palette = shell-call shell palette | from json

        if not ($palette.background ++ $palette.accent | all { ($in | describe) in [int float] }) { error make {msg: "palette is not numeric"} }

        let float = {|x| $x | into string | if $in =~ '[.e]' { $in } else { $"($in).0" } }
        let vec3 = {|v| $"vec3\(($v | each {|c| do $float $c } | str join ', ')\)" }

        {
            "const vec3 BACKGROUND": (do $vec3 $palette.background)
            "const vec3 ACCENT": (do $vec3 $palette.accent)
        } | items {|declaration, value| [$declaration $"($declaration) = ($value);"] } | into record
    } catch { {} }
}

def render [entry: string, shader: record]: nothing -> path {
    let variant = $entry | split row ":" | get 1?
    let constants = if $shader.themed { theme-constants } else { {} }
        | merge (if $variant == null { {} } else {
            {"const int VARIANT": $"const int VARIANT = ($shader.variants | enumerate | where item == $variant | get index.0);"}
        })

    let text = open --raw (shader-dir | path join $"($shader.name).frag") | lines | each {|line|
        let include = $line | parse --regex '^#include "(?<file>[^"]+)"$' | get file.0?
        if $include != null { return (open --raw (shader-dir | path join $include) | lines) }
        let declaration = $line | parse --regex '^(?<decl>const \w+ \w+) = ' | get decl.0?
        $constants | get --optional ($declaration | default "") | default $line
    } | flatten | str join "\n"

    mkdir (render-dir)
    let out = render-dir | path join $"($entry | str replace ':' '@').frag"
    $"($text)\n" | save-atomic $out

    $out
}

def load [damage: int, shader: string]: nothing -> nothing {
    ^hyprctl eval 'hl.config({ decoration = { screen_shader = "" } })' o> /dev/null
    ^hyprctl eval $"hl.config\({ debug = { damage_tracking = ($damage) } }\)" o> /dev/null
    ^hyprctl eval $"hl.config\({ decoration = { screen_shader = [[($shader)]] } }\)" o> /dev/null
}

def entry-load [entry: string, shaders: table]: nothing -> nothing {
    let shader = $shaders | where name == ($entry | split row ":" | first) | first
    load (if $shader.cost == frame { $DAMAGE_NONE } else { $DAMAGE_FULL }) (render $entry $shader)
}

# The shader desktop/hyprland's screen_shader starts each login with, null when unset.
def login-default []: nothing -> any {
    let entry = try { open --raw (xdg config hypr shader) | str trim } catch { "" }
    if $entry == "" { null } else { $entry }
}

def apply [entry: string, shaders: table]: nothing -> nothing {
    if $entry == off {
        load $DAMAGE_FULL ""
        # tied to the instance, so this login's off holds over a login default
        session-state-set shader off
        notify Shader Off
        return
    }

    entry-load $entry $shaders
    session-state-set shader $entry
    state-set shader-last $entry
    notify Shader (entry-label $entry $shaders)
}

def "main get" [--json] {
    if (hyprland-instance) == "" { return (status-print (status-record Shader none --available=false) $json) }

    let entry = current
    if not $json { return $entry }

    let shaders = shaders
    let text = match $entry { off => "Off", custom => "Custom", _ => (entry-label $entry $shaders) }

    status-print (status-record Shader $entry --text $text --states ([off] | append (entries $shaders))) true
}

def "main list" [] { print (entries (shaders) | str join "\n") }
def "main status" [] { {current: (current), shaders: (shaders | select name label doc cost variants tool)} | to json --raw }

# Each press a latest-run: a burst ends on the entry its last press picked.
def shader-set [entry: string]: nothing -> nothing { latest-run Shader $entry _apply $entry }

def "main _apply" [entry: string] { if not (latest-superseded) { apply $entry (shaders) } }

def "main off" [] { shader-set off }

# This login's shader, else the login default; power saver drops all but colorblind correction.
def "main reapply" [] {
    let picked = session-state-get shader | default (login-default)

    if $picked == null or $picked == off { return }
    if (state-get powersaver --volatile) == on and not ($picked | str starts-with $SAVER_KEEPS) { return }

    let shaders = shaders
    let entry = try { entry-parse $picked $shaders }

    if $entry != null and $entry != off {
        entry-load $entry $shaders
        # the bar's Display badge shows a running shader: no toast at login, only the ping
        shell-call toggles changed toggle-shader.nu | complete | ignore
    }
}

# on goes off, off brings back the last shader used
def "main toggle" [] {
    let shaders = shaders

    if (latest-want | default (current)) != off { return (shader-set off) }
    if ($shaders | is-empty) {
        notify-failed Shader "no shader installed"
        exit 1
    }

    shader-set (try { entry-parse (state-get shader-last) $shaders } catch { entries $shaders | first })
}

def "main set" [entry: string] { shader-set (entry-parse $entry (shaders)) }

# Shader: get [--json], list, set <entry> or the entry alone (get round-trips), off, toggle (off/last; bare call).
def main [entry?: string] { if $entry == null { main toggle } else { main set $entry } }
