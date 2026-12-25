#!/usr/bin/env -S nu --no-config-file
# per-monitor brightness in percent keyed by hyprland output name: the laptop backlight, else ddc

const HERE = path self | path expand | path dirname
use std/assert
use ($HERE | path join lib shell.nu) [backlight-percent file-save-atomic]

def runtime-dir []: nothing -> path {
    let dir = $env.XDG_RUNTIME_DIR? | default /tmp
    assert ($dir | str starts-with "/") $"runtime-dir: ($dir) is not absolute"
    assert (($dir | path type) == dir) $"runtime-dir: no dir ($dir), flock could not make its lock"
    $dir
}
# "<connector>\t<bus>" lines, also read by hyprland/screen-dim.nu; per boot, i2c bus numbers are not stable
def bus-map-file []: nothing -> path { runtime-dir | path join ddcutil-bus-map.tsv }
# every ddcutil access, shared with media-key.nu and screen-dim.nu: ddcutil's own i2c flock fails instead of waiting
def ddc-lock []: nothing -> path { runtime-dir | path join ddc-i2c.lock }
const SLEEP_MULTIPLIER = "0.2"
const VCP_BRIGHTNESS = "10"
const PERCENT_MAX = 100
# VCP 0x10 maximum when ddcutil cannot report one: most monitors use 100, so percent maps straight to raw
const VCP_MAX_DEFAULT = 100
# an output name as hyprland and drm write it; it names a file here
const CONNECTOR = '^[\w-]+$'
# internal panels speak no ddc/ci: their brightness is the backlight's, and a ddcutil probe there only errors
const INTERNAL_PANEL = '^(eDP|LVDS|DSI)-'

# read once per bus map; bus-map-refresh drops them all, so a monitor swapped onto the same port reads its own maximum
def vcp-max-file [connector: string, bus: string]: nothing -> path {
    assert ($connector =~ $CONNECTOR) $"vcp-max-file: connector '($connector)'"
    assert ($bus =~ '^\d+$') $"vcp-max-file: bus '($bus)' is no i2c number"
    runtime-dir | path join $"ddc-vcp-max.($connector).($bus)"
}

# atomic, as a concurrent set may read it while get rewrites it; best effort, a refresh may remove the temp file
def vcp-max-save [connector: string, bus: string, max: int] {
    assert (not (internal $connector)) $"vcp-max-save: ($connector) is an internal panel, its level is the backlight's"
    assert ($max >= 0) $"vcp-max-save: a maximum of ($max) on ($connector)"
    try { $max | into string | file-save-atomic (vcp-max-file $connector $bus) }
}

# getvcp --brief prints "VCP 10 C <cur> <max>"; VCP_MAX_DEFAULT when the monitor reports no maximum
def vcp-parse [stdout: string]: nothing -> record {
    let fields = $stdout | split row " "
    if ($fields | length) < 4 or $fields.1? != $VCP_BRIGHTNESS {
        error make {msg: $"vcp-parse: ($stdout | to nuon) is no answer for ($VCP_BRIGHTNESS)"}
    }
    let max = $fields | get 4? | default "" | str trim
    let vcp = {cur: ($fields | get 3 | str trim | into int), max: (if $max in ["" "0"] { $VCP_MAX_DEFAULT } else { $max | into int })}
    assert ($vcp.cur >= 0) $"vcp-parse: level ($vcp.cur)"
    assert ($vcp.max > 0) $"vcp-parse: maximum ($vcp.max)"
    $vcp
}

def vcp-read [bus: string]: nothing -> record {
    assert ($bus =~ '^\d+$') $"vcp-read: bus '($bus)' is no i2c number"
    let got = ^flock (ddc-lock) ddcutil --bus $bus --sleep-multiplier $SLEEP_MULTIPLIER getvcp $VCP_BRIGHTNESS --brief e> /dev/null
        | complete
    assert ($got.exit_code != 0 or $got.stdout != "") $"vcp-read: bus ($bus) answered nothing and reported success"
    $got
}

def vcp-max [connector: string, bus: string]: nothing -> int {
    let file = vcp-max-file $connector $bus
    let cached = try { open --raw $file | decode utf-8 | str trim | into int } catch { null }
    assert ($cached == null or $cached >= 0) $"vcp-max: ($file) holds ($cached)"
    assert ($VCP_MAX_DEFAULT > 0) "vcp-max: a default of 0 would set every level to 0"

    if $cached != null { return $cached }

    let got = vcp-read $bus
    if $got.exit_code != 0 { return $VCP_MAX_DEFAULT }

    let max = (vcp-parse $got.stdout).max
    assert ($max > 0) $"vcp-max: ($connector) with a maximum of ($max), every level would be 0"
    vcp-max-save $connector $bus $max
    $max
}

def bus-map-refresh []: nothing -> table {
    let map = ^flock (ddc-lock) ddcutil detect --brief e> /dev/null | complete | get stdout
        | parse -r 'I2C bus:\s+\S*i2c-(?<bus>\d+)\s+DRM connector:\s+card\d+-(?<connector>\S+)'
        | select connector bus | where connector !~ $INTERNAL_PANEL

    let file = bus-map-file
    assert ($file != (ddc-lock)) $"bus-map-refresh: ($file) is the lock, renaming over it frees it"
    $map | to tsv --noheaders | file-save-atomic $file

    let stale = glob ($file | path dirname | path join "ddc-vcp-max.*")
    assert ((ddc-lock) not-in $stale) "bus-map-refresh: the lock counts as a stale maximum"
    if ($stale | is-not-empty) { rm -f ...$stale }

    $map
}

def bus-find [connector: string]: nothing -> any {
    assert ($connector != "") "bus-find: no connector"
    assert (not (internal $connector)) $"bus-find: ($connector) is an internal panel, which speaks no ddc"
    let cached = if (bus-map-file | path exists) {
        open --raw (bus-map-file) | lines | split column "\t" connector bus
    } else { [] }
    assert ($cached | all {|row| $row.bus? =~ '^\d+$' }) $"bus-find: (bus-map-file) holds a row without a bus"
    let bus = $cached | where connector == $connector | get 0?.bus
        | default { bus-map-refresh | where connector == $connector | get 0?.bus }
    assert ($bus == null or $bus =~ '^\d+$') $"bus-find: ($connector) on bus '($bus)'"
    $bus
}

def internal [connector: string]: nothing -> bool {
    assert ($connector =~ $CONNECTOR) $"monitor-brightness: '($connector)' is no output name"
    $connector =~ $INTERNAL_PANEL
}

def main [] {
    print --stderr (help main)
    exit 2
}

def "main get" [connector: string] {
    if (internal $connector) {
        if (glob /sys/class/backlight/* | is-empty) { exit 1 }
        print (backlight-percent)
        return
    }

    mut bus = bus-find $connector
    if $bus == null { exit 1 }

    mut vcp = vcp-read $bus
    if $vcp.exit_code != 0 {
        $bus = bus-map-refresh | where connector == $connector | get 0?.bus
        if $bus == null { exit 1 }
        $vcp = vcp-read $bus
        if $vcp.exit_code != 0 { exit 1 }
    }

    let got = vcp-parse $vcp.stdout
    assert ($bus != null) $"get: ($connector) answered on no bus"
    vcp-max-save $connector $bus $got.max
    let percent = if $got.max > 0 { $got.cur * $PERCENT_MAX // $got.max } else { 0 }
    assert ($percent >= 0) $"get: ($connector) at ($percent)%"
    print $percent
}

def "main set" [connector: string, percent: int] {
    let percent = [0 ([$percent $PERCENT_MAX] | math min)] | math max
    assert ($percent >= 0) $"set: ($percent)%"
    assert ($percent <= $PERCENT_MAX) $"set: ($percent)%"

    if (internal $connector) {
        if (glob /sys/class/backlight/* | is-empty) { exit 1 }
        ^brightnessctl -q -c backlight set $"($percent)%" o+e> /dev/null
        return
    }

    let bus = bus-find $connector
    if $bus == null { exit 1 }

    assert ($bus =~ '^\d+$') $"set: bus '($bus)' is no i2c number"
    let max = vcp-max $connector $bus
    let raw = $percent * $max // $PERCENT_MAX
    assert ($raw >= 0) $"set: raw level ($raw)"
    assert ($raw <= $max) $"set: raw level ($raw), past the monitor's ($max)"
    ^flock (ddc-lock) ddcutil --bus $bus --noverify --sleep-multiplier $SLEEP_MULTIPLIER setvcp $VCP_BRIGHTNESS $raw o+e> /dev/null
}

def "main refresh" [] {
    let map = bus-map-refresh
    assert (bus-map-file | path exists) "refresh: no bus map written"
    assert ($map | all {|row| not (internal $row.connector) }) $"refresh: an internal panel in the bus map: ($map | to nuon)"
}
