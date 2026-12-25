#!/usr/bin/env -S nu --no-config-file
# Each .frag carries @label, @doc, @cost (scanout: no direct scanout, frame: also a redraw every frame), and optional
# @variants, @tool (folded under the Display panel's tools) and @themed (the theme's colours replace its own).

use std/assert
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
const OFF = "off"
# a screen_shader this toggle did not load
const CUSTOM = "custom"
# what an entry can never be called: the states and status-record's word for no session
const NAMES_RESERVED = [$OFF $CUSTOM none]
# <name>, or <name>:<variant>, which a file name spells with the @
const ENTRY = '^[a-z0-9-]+(:[a-z0-9-]+)?$'
const DECLARATION = '^const \w+ \w+$'
const VARIANT_DECLARATION = "const int VARIANT"
const COLOR_LINE = 'vec3\([^,]+, [^,]+, [^,]+\);$'
# an entry alone sets it, unless main has a verb of that name
const VERBS = [get list status set off toggle reapply]
# the brackets the path is quoted in for hyprland's lua
const LUA_QUOTE_END = "]]"

def shader-dir []: nothing -> path { xdg config hypr shaders }

def render-dir []: nothing -> path {
    let dir = xdg runtime shaders
    assert ($dir != (shader-dir)) $"render-dir: a rendered shader would replace its source in ($dir)"
    assert ($LUA_QUOTE_END not-in $dir) $"render-dir: hyprland's lua would end the path early: ($dir)"
    $dir
}

def shaders []: nothing -> table {
    let shaders = glob (shader-dir | path join *.frag) | sort | each {|file|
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

    assert ($shaders | all { $in.name not-in $NAMES_RESERVED }) $"shaders: a shader is called like a state: ($shaders.name | str join ', ')"
    assert ($shaders | all { $in.name not-in $VERBS }) $"shaders: a shader is called like a verb: ($shaders.name | str join ', ')"
    assert ($shaders | all { $in.label != "" }) "shaders: one has no @label"
    assert ($shaders | all { $in.doc != "" }) "shaders: one has no @doc"
    assert ($shaders | all { ($in.variants | uniq | length) == ($in.variants | length) }) "shaders: one lists a variant twice"
    $shaders
}

def entries [shaders: table]: nothing -> list<string> {
    let entries = $shaders | each {|s| if ($s.variants | is-empty) { [$s.name] } else { $s.variants | each { $"($s.name):($in)" } } }
        | flatten
    assert ($entries | all { $in =~ $ENTRY }) $"entries: one is no name or name:variant: ($entries | str join ', ')"
    assert (($entries | length) >= ($shaders | length)) "entries: a shader cannot be picked"
    assert (($entries | uniq | length) == ($entries | length)) $"entries: one twice in ($entries | str join ', ')"
    $entries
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

    let shown = if $path in ["" "[[EMPTY]]"] {
        $OFF
    } else if ($path | path dirname) == (render-dir) and ($path ends-with ".frag") {
        $path | path parse | get stem | str replace "@" ":"
    } else {
        $CUSTOM
    }

    assert ($shown != "") $"current: ($path) shows as no entry"
    assert ("@" not-in $shown) $"current: ($shown) is a file's name, not an entry"
    $shown
}

def entry-label [entry: string, shaders: table]: nothing -> string {
    let parts = $entry | split row ":"
    let found = $shaders | where name == $parts.0
    assert (($parts | length) <= 2) $"entry-label: ($entry) has more than a name and a variant"
    assert (($found | length) == 1) $"entry-label: ($found | length) shaders are called ($parts.0)"
    let label = $found.0.label
    if ($parts | length) == 1 { $label } else { $"($label): ($parts.1 | str capitalize)" }
}

def theme-constants []: nothing -> record {
    let constants = try {
        let palette = shell-call shell palette | from json

        if not ($palette.background ++ $palette.accent | all { ($in | describe) in [int float] }) { error make {msg: "palette is not numeric"} }

        let float = {|x| $x | into string | if $in =~ '[.e]' { $in } else { $"($in).0" } }
        let vec3 = {|v| $"vec3\(($v | each {|c| do $float $c } | str join ', ')\)" }

        {
            "const vec3 BACKGROUND": (do $vec3 $palette.background)
            "const vec3 ACCENT": (do $vec3 $palette.accent)
        } | items {|declaration, value| [$declaration $"($declaration) = ($value);"] } | into record
    } catch { {} }

    assert (($constants | columns | length) in [0 2]) "theme-constants: the background without its accent, or the other way round"
    assert ($constants | columns | all { $in =~ $DECLARATION }) $"theme-constants: no line declares one of ($constants | columns | str join ', ')"
    assert ($constants | values | all { $in =~ $COLOR_LINE }) $"theme-constants: a colour has three channels: ($constants | values | str join ' ')"
    assert ($constants | items {|name, line| $line | str starts-with $"($name) = " } | all { $in }) "theme-constants: a line sets another constant"
    $constants
}

def render [entry: string, shader: record]: nothing -> path {
    let variant = $entry | split row ":" | get 1?
    assert ($VARIANT_DECLARATION =~ $DECLARATION) $"render: no line of a shader is matched by ($VARIANT_DECLARATION)"
    assert (($entry | split row ":" | first) == $shader.name) $"render: ($entry) is not made from ($shader.name)"
    assert (($variant != null) == ($shader.variants | is-not-empty)) $"render: ($entry) names a variant or none, ($shader.name) is the other kind"
    assert ($variant == null or $variant in $shader.variants) $"render: ($shader.name) has no variant ($variant)"
    let constants = if $shader.themed { theme-constants } else { {} }
        | merge (if $variant == null { {} } else {
            {$VARIANT_DECLARATION: $"($VARIANT_DECLARATION) = ($shader.variants | enumerate | where item == $variant | get index.0);"}
        })

    let text = open --raw (shader-dir | path join $"($shader.name).frag") | lines | each {|line|
        let include = $line | parse --regex '^#include "(?<file>[^"]+)"$' | get file.0?
        if $include != null { return (open --raw (shader-dir | path join $include) | lines) }
        let declaration = $line | parse --regex '^(?<decl>const \w+ \w+) = ' | get decl.0?
        $constants | get --optional ($declaration | default "") | default $line
    } | flatten | str join "\n"

    assert ("#include" not-in $text) $"render: ($entry) keeps an include, hyprland resolves none"
    assert ($text =~ '\bvoid main\b') $"render: ($entry) has no main, the screen would go black"
    assert ($variant == null or ($constants | get $VARIANT_DECLARATION) in $text) $"render: ($entry) shows the default variant"
    mkdir (render-dir)
    let out = render-dir | path join $"($entry | str replace ':' '@').frag"
    assert (":" not-in ($out | path basename)) $"render: ($out) is read back as another entry"
    assert (($out | path dirname) == (render-dir)) $"render: ($out) would read as a custom shader"
    $"($text)\n" | save-atomic $out

    $out
}

def load [damage: int, shader: string]: nothing -> nothing {
    assert ($damage in [$DAMAGE_NONE $DAMAGE_FULL]) $"load: hyprland tracks no damage ($damage)"
    assert ($LUA_QUOTE_END not-in $shader) $"load: the path ends its own quote: ($shader)"
    assert ($shader == "" or ($shader | str starts-with "/")) $"load: hyprland would look for ($shader) in its own directory"
    ^hyprctl eval 'hl.config({ decoration = { screen_shader = "" } })' o> /dev/null
    ^hyprctl eval $"hl.config\({ debug = { damage_tracking = ($damage) } }\)" o> /dev/null
    ^hyprctl eval $"hl.config\({ decoration = { screen_shader = [[($shader)]] } }\)" o> /dev/null
}

def entry-load [entry: string, shaders: table]: nothing -> nothing {
    let found = $shaders | where name == ($entry | split row ":" | first)
    assert (($found | length) == 1) $"entry-load: ($found | length) shaders for ($entry)"
    let shader = $found | first
    assert ("frame" in $COSTS) "entry-load: no shader is redrawn every frame"
    assert ($DAMAGE_NONE != $DAMAGE_FULL) "entry-load: a frame shader redraws like a still one"
    assert ($shader.cost in $COSTS) $"entry-load: ($entry) costs ($shader.cost), it may freeze between frames"
    load (if $shader.cost == frame { $DAMAGE_NONE } else { $DAMAGE_FULL }) (render $entry $shader)
}

# The shader desktop/hyprland's screen_shader starts each login with, null when unset.
def login-default []: nothing -> any {
    let entry = try { open --raw (xdg config hypr shader) | str trim } catch { "" }
    if $entry == "" { null } else { $entry }
}

def apply [entry: string, shaders: table]: nothing -> nothing {
    assert ($entry != $CUSTOM) "apply: a shader loaded by hand cannot be loaded again"
    assert ($entry == $OFF or $entry in (entries $shaders)) $"apply: ($entry) is no entry"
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
    assert ((session-state-get shader) == $entry) $"apply: a compositor reload would not bring ($entry) back"
    assert ((state-get shader-last) == $entry) $"apply: toggle would not bring ($entry) back"
    notify Shader (entry-label $entry $shaders)
}

def "main get" [--json] {
    if (hyprland-instance) == "" { return (status-print (status-record Shader none --available=false) $json) }

    let entry = current
    if not $json { return $entry }

    let shaders = shaders
    let text = match $entry { off => "Off", custom => "Custom", _ => (entry-label $entry $shaders) }

    assert ($text != "") $"get: ($entry) shows as nothing"
    status-print (status-record Shader $entry --text $text --states ([off] | append (entries $shaders))) true
}

def "main list" [] { print (entries (shaders) | str join "\n") }
def "main status" [] { {current: (current), shaders: (shaders | select name label doc cost variants tool)} | to json --raw }

# Each press a latest-run: a burst ends on the entry its last press picked.
def shader-set [entry: string]: nothing -> nothing {
    assert ($entry =~ $ENTRY) $"shader-set: ($entry) is no entry"
    assert ($entry not-in [$CUSTOM none]) $"shader-set: ($entry) is only ever read"
    latest-run Shader $entry _apply $entry
}

def "main _apply" [entry: string] { if not (latest-superseded) { apply $entry (shaders) } }

def "main off" [] { shader-set off }

# This login's shader, else the login default; power saver drops all but colorblind correction.
def "main reapply" [] {
    let picked = session-state-get shader | default (login-default)

    if $picked == null or $picked == off { return }
    if (state-get powersaver --volatile) == on and not ($picked | str starts-with $SAVER_KEEPS) { return }

    let shaders = shaders
    assert ($SAVER_KEEPS =~ $ENTRY) $"reapply: ($SAVER_KEEPS) names no shader to keep in power saver"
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

    let entry = try { entry-parse (state-get shader-last) $shaders } catch { entries $shaders | first }
    assert ($entry in (entries $shaders) or $entry == $OFF) $"toggle: ($entry) is no entry"
    shader-set $entry
}

def "main set" [entry: string] { shader-set (entry-parse $entry (shaders)) }

# Shader: get [--json], list, set <entry> or the entry alone (get round-trips), off, toggle (off/last; bare call).
def main [entry?: string] { if $entry == null { main toggle } else { main set $entry } }
