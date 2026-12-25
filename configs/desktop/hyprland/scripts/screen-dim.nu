#!/usr/bin/env -S nu --no-config-file
# The pre-dim levels outlive a crash for the login's restore: a dimmed monitor keeps the low level in its own firmware.

const DDC_LOW = 10
const BACKLIGHT_LOW_PCT = 10
const VCP_BRIGHTNESS = "10"
const BACKLIGHT_LINE = "backlight"
const KBD_LINE = "kbd"
const DDC_LINE = "ddc"
# internal panels speak no ddc/ci (the backlight dims them): quickshell's monitor-brightness.nu skips the same ones
const INTERNAL_PANEL = '^(eDP|LVDS|DSI)-'
const SELF = path self

def runtime-dir []: nothing -> path { $env.XDG_RUNTIME_DIR? | default /tmp }

def state-file []: nothing -> path {
    $env.XDG_STATE_HOME? | default ($nu.home-dir | path join .local state) | path join screen-dim
}

# `ddc <connector> <level>` lines a restore could not set (monitor unplugged or asleep); later restores retry them.
def pending-file []: nothing -> path { $"(state-file)-pending" }

def backlight []: nothing -> bool { glob /sys/class/backlight/* | is-not-empty }

# Connector and bus per ddc/ci monitor; under the ddc lock, so ddcutil itself, never the locking monitor-brightness.nu.
def monitors [wanted: list<string> = []]: nothing -> table<connector: string, bus: string> {
    let mapped = try {
        open --raw (runtime-dir | path join ddcutil-bus-map.tsv) | lines | split column "\t" connector bus
    } catch { [] }

    if ($mapped | is-not-empty) and ($wanted | all { $in in $mapped.connector }) { return $mapped }

    ^ddcutil detect --terse | complete | get stdout
    | parse --regex 'I2C bus:\s+\S*i2c-(?<bus>\d+)\s+DRM connector:\s+card\d+-(?<connector>\S+)'
    | select connector bus | where connector !~ $INTERNAL_PANEL
}

def kbd-lights []: nothing -> list<string> { glob /sys/class/leds/*kbd_backlight* | path basename }

# Written before the levels it holds are lowered: a crash or suspend in between leaves a restore its pre-dim levels.
# Its lines are `backlight <level>`, `kbd <device> <level>`, `ddc <connector> <level>`; raw levels survive a reboot.
def state-save [levels: list<string>]: nothing -> nothing {
    mkdir (state-file | path dirname)
    $levels | str join "\n" | save --force $"(state-file).new"
    mv --force $"(state-file).new" (state-file)
}

def dim [ddc: bool]: nothing -> nothing {
    if (state-file | path exists) { return }

    let panel = if (backlight) {
        let fields = ^brightnessctl -m --class=backlight | complete | get stdout | lines | get --optional 0 | default "" | split row ","
        let level = $fields | get --optional 2 | default ""
        let percent = $fields | get --optional 3 | default "" | str trim --right --char "%"

        if $level =~ '^\d+$' and $percent =~ '^\d+$' and ($percent | into int) > $BACKLIGHT_LOW_PCT {
            [$"($BACKLIGHT_LINE) ($level)"]
        } else { [] }
    } else { [] }

    let keyboards = kbd-lights | each {|device|
        let current = ^brightnessctl --device $device get | complete | get stdout | str trim
        if $current =~ '^[1-9]\d*$' { {device: $device, line: $"($KBD_LINE) ($device) ($current)"} }
    } | compact

    # the lights go down before the ddc reads, which take seconds
    let lights = $panel ++ ($keyboards | each { $in.line })
    state-save $lights
    if ($panel | is-not-empty) { ^brightnessctl --quiet --class=backlight set $"($BACKLIGHT_LOW_PCT)%" | complete | ignore }
    for keyboard in $keyboards { ^brightnessctl --quiet --device $keyboard.device set 0 | complete | ignore }

    if not $ddc or (which ddcutil | is-empty) { return }

    let bright = monitors | par-each {|monitor|
        let current = ^ddcutil --bus $monitor.bus getvcp $VCP_BRIGHTNESS --terse | complete | get stdout | split row " " | get --optional 3
        if $current == null or $current !~ '^\d+$' or ($current | into int) <= $DDC_LOW { return null }
        {bus: $monitor.bus, line: $"($DDC_LINE) ($monitor.connector) ($current)"}
    } | compact

    if ($bright | is-empty) { return }
    state-save ($lights ++ ($bright | each { $in.line }))
    $bright | par-each {|monitor|
        ^ddcutil --bus $monitor.bus setvcp $VCP_BRIGHTNESS ($DDC_LOW | into string) --noverify | complete
    } | ignore
}

def restore []: nothing -> nothing {
    if not (state-file | path exists) and not (pending-file | path exists) { return }

    let lines = if (state-file | path exists) { open --raw (state-file) | lines } else { [] }

    # the panel and keyboard light are not retried like a monitor: a light that refuses is gone or the user's to set
    let lights = (
        ($lines | parse $"($BACKLIGHT_LINE) {level}" | each {|saved| [--class=backlight $saved.level] })
        ++ ($lines | parse $"($KBD_LINE) {device} {level}" | each {|saved| [--device $saved.device $saved.level] })
    )

    for light in $lights {
        let set = ^brightnessctl --quiet ...($light | drop) set ($light | last) | complete
        if $set.exit_code != 0 { print -e $"screen-dim: could not restore ($light | str join ' '): ($set.stderr | str trim)" }
    }

    let pending = if (pending-file | path exists) { open --raw (pending-file) | lines } else { [] }

    # this dim's level wins over an older pending one of the same monitor
    let saved_monitors = $pending ++ $lines | parse $"($DDC_LINE) {connector} {level}" | reverse | uniq-by connector
    let unset = if ($saved_monitors | is-empty) or (which ddcutil | is-empty) { $saved_monitors } else {
        let buses = monitors $saved_monitors.connector
        $saved_monitors | par-each {|saved|
            let bus = $buses | where connector == $saved.connector | get --optional 0.bus
            if $bus != null and (^ddcutil --bus $bus setvcp $VCP_BRIGHTNESS $saved.level --noverify | complete).exit_code == 0 {
                return null
            }
            $saved
        } | compact
    }

    if ($unset | is-empty) {
        rm --force (pending-file)
    } else {
        $unset | each { $"($DDC_LINE) ($in.connector) ($in.level)" } | str join "\n" | save --force $"(pending-file).new"
        mv --force $"(pending-file).new" (pending-file)
    }

    rm --force (state-file)
}

# One run at a time: a resume during the slow ddc dim waits, so restore never reads a half-written state.
def main [
    action: string
    --no-ddc # leave ddc/ci monitors alone (hyprland's idle_dim_monitors)
] {
    if $action not-in [dim restore] { error make {msg: $"screen-dim: action is dim or restore, not ($action)"} }

    let verb = if $action == dim and $no_ddc { "locked-dim-panel" } else { $"locked-($action)" }
    ^flock (runtime-dir | path join ddc-i2c.lock) nu --no-config-file $SELF $verb
}

def "main locked-dim" [] { dim true }
def "main locked-dim-panel" [] { dim false }
def "main locked-restore" [] { restore }
