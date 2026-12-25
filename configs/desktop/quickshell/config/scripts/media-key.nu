#!/usr/bin/env -S nu --no-config-file

const HERE = path self | path expand | path dirname
use std/assert
use ($HERE | path join lib shell.nu) [SHELL_CONFIG backlight-percent dotfiles-repo shell-call]

const VOLUME_STEP_PERCENT = 5
const VOLUME_MAX_PERCENT = 100
const BRIGHTNESS_STEP_PERCENT = 5
# color-grading.py's BRIGHTNESS_PERCENT_MAX: the matrix scale goes past full
const SOFTWARE_BRIGHTNESS_MAX_PERCENT = 150
const MONITOR_BRIGHTNESS = ($SHELL_CONFIG | path join scripts monitor-brightness.nu)

const OSD_KEYS = [icon value message progressText max]

def osd [shown: record]: nothing -> nothing {
    assert ($shown | columns | all { $in in $OSD_KEYS }) $"osd: the shell ignores one of ($shown | columns | str join ' ')"
    assert ($shown.icon =~ '^[a-z-]+$') $"osd: icon '($shown.icon)'"
    assert (("value" in $shown) != ("message" in $shown)) $"osd: a bar or a line, one of them: ($shown | to nuon)"
    assert ("value" not-in $shown or ($shown.value | describe) == int) $"osd: value ($shown.value?) is no whole percent"
    assert (($shown.value? | default 0) >= 0) $"osd: value ($shown.value?)"
    assert ("progressText" not-in $shown or "value" in $shown) $"osd: ($shown.progressText?) beside no bar"
    assert ("max" not-in $shown or "value" in $shown) $"osd: a maximum of ($shown.max?) for no bar"
    assert (($shown.max? | default 1) > 0) $"osd: a bar up to ($shown.max?)"
    assert ($shown.progressText? != "") "osd: an empty text hides the percent"
    shell-call osd present ($shown | to json -r) | complete | ignore
}

const SINK = "@DEFAULT_AUDIO_SINK@"
const SOURCE = "@DEFAULT_AUDIO_SOURCE@"

# wpctl's `Volume: 0.45 [MUTED]` as a percent and a mute flag.
def node-volume [node: string]: nothing -> record<percent: int, muted: bool> {
    assert ($node in [$SINK $SOURCE]) $"node-volume: ($node) is neither default node"
    let line = ^wpctl get-volume $node
    let level = $line | parse -r '^Volume: (?<level>[\d.]+)' | get --optional 0.level
    if $level == null { error make {msg: $"node-volume: wpctl answered ($line | to nuon) for ($node)"} }
    let percent = ($level | into float) * 100 | math round | into int
    assert ($percent >= 0) $"node-volume: ($node) at ($percent)%"
    {percent: $percent, muted: ($line =~ '\[MUTED\]')}
}

# The level it reached, a muted sink's too: its bar moves under the muted icon.
def volume-osd []: nothing -> nothing {
    let sink = node-volume $SINK
    if not $sink.muted { osd {icon: volume, value: $sink.percent}; return }
    osd {icon: volume-muted, value: $sink.percent, progressText: $"Muted ($sink.percent)%"}
}

def brightness-step [delta: int]: nothing -> nothing {
    assert ($delta != 0) "brightness-step: a step of 0 changes nothing"
    assert (($delta | math abs) <= 100) $"brightness-step: a step of ($delta)%"
    if (glob /sys/class/backlight/* | is-empty) {
        # own lock, never ddc-i2c.lock: the called monitor-brightness takes that one, so sharing it would deadlock
        let lock = $env.XDG_RUNTIME_DIR | path join media-key-ddc.lock
        assert (($lock | path dirname | path type) == dir) $"brightness-step: no runtime dir for ($lock)"
        assert (($lock | path basename) != "ddc-i2c.lock") "brightness-step: monitor-brightness would wait on the lock held here"
        assert ($env.CURRENT_FILE | path exists) $"brightness-step: ($env.CURRENT_FILE) cannot call itself"
        ^flock -n -E 0 $lock $env.CURRENT_FILE _ddc-step $delta
        return
    }

    let sign = if $delta > 0 { "+" } else { "-" }
    ^brightnessctl -q -c backlight set $"($delta | math abs)%($sign)"
    if (backlight-percent) < 1 { ^brightnessctl -q -c backlight set 1% }
    osd {icon: brightness, value: (backlight-percent)}
}

# The bar's player through the shell's media target; playerctl's first player while the shell is down or has none.
def media-step [ipc_function: string, playerctl_verb: string, icon: string]: nothing -> nothing {
    assert ($ipc_function in [playPause next previous stop]) $"media-step: the shell has no media function ($ipc_function)"
    assert (($ipc_function | str kebab-case) == $playerctl_verb) $"media-step: ($ipc_function) and playerctl's ($playerctl_verb) differ"
    assert ($icon == $"media-($playerctl_verb | split row '-' | first)") $"media-step: icon ($icon) for ($playerctl_verb)"
    let call = shell-call media $ipc_function | complete

    # anything but the handler's json falls back too
    let shown = if $call.exit_code == 0 { try { $call.stdout | from json | select icon title } catch { null } }

    if $shown != null {
        assert ($shown.icon | str starts-with "media-") $"media-step: the shell answered ($ipc_function) with icon ($shown.icon)"
        osd {icon: $shown.icon, message: $shown.title}

        return
    }

    let fallback = ^playerctl $playerctl_verb | complete
    if $fallback.exit_code != 0 { osd {icon: $icon, message: "No player"}; return }
    osd {icon: $icon, message: (^playerctl metadata title | complete | get stdout | str trim)}
}

# The color-grading matrix scale, for outputs ddc and the backlight cannot reach.
def software-brightness-step [delta: int]: nothing -> nothing {
    assert ($SOFTWARE_BRIGHTNESS_MAX_PERCENT >= 100) "software-brightness-step: the bar ends before full brightness"
    assert ($delta != 0) "software-brightness-step: a step of 0 changes nothing"
    assert (($delta | math abs) < $SOFTWARE_BRIGHTNESS_MAX_PERCENT) $"software-brightness-step: a step of ($delta)%"
    let grading = dotfiles-repo | path join configs desktop color-grading scripts color-grading.py
    assert ($grading | path exists) $"software-brightness-step: no ($grading)"
    let sign = if $delta > 0 { "+" } else { "-" }
    let set = ^$grading set brightness $"($sign)($delta | math abs)" | complete

    if $set.exit_code != 0 { osd {icon: brightness, message: "No color grading"}; return }

    let percent = ^$grading get brightness | str trim | into int
    assert ($percent > 0) $"software-brightness-step: ($percent)% blacks the screen out"
    assert ($percent <= $SOFTWARE_BRIGHTNESS_MAX_PERCENT) $"software-brightness-step: ($percent)%, past the bar's end"
    osd {icon: brightness, value: $percent, max: $SOFTWARE_BRIGHTNESS_MAX_PERCENT, progressText: $"($percent)%"}
}

def kbd-step [next_from: closure]: nothing -> nothing {
    let device = glob /sys/class/leds/*kbd_backlight*/brightness | get 0? | default "" | path dirname | path basename

    if $device == "" { osd {icon: keyboard-backlight-off, message: "No keyboard backlight"}; return }
    assert ($device | str contains kbd_backlight) $"kbd-step: ($device) is no keyboard light"

    let current = ^brightnessctl -d $device -m get | into int
    let max = ^brightnessctl -d $device -m max | into int
    let next = do $next_from $current $max
    assert ($max > 0) $"kbd-step: ($device) has no levels"
    assert ($current >= 0) $"kbd-step: ($device) at ($current)"
    assert ($current <= $max) $"kbd-step: ($device) at ($current) of ($max)"
    assert (($next | describe) == int) $"kbd-step: next level ($next | to nuon)"
    assert ($next >= 0) $"kbd-step: next level ($next)"
    assert ($next <= $max) $"kbd-step: next level ($next) of ($max)"
    ^brightnessctl -q -d $device set $next

    if $next == 0 {
        osd {icon: keyboard-backlight-off, message: "Keyboard light off"}
    } else {
        osd {icon: keyboard-backlight, value: ($next * 100 // $max)}
    }
}

def main []: nothing -> nothing {
    let verbs = scope commands | where name =~ '^main [a-z]' | get name | str replace 'main ' ''
    assert ($verbs | is-not-empty) "media-key: no commands to name"
    assert ("_ddc-step" not-in $verbs) "media-key: the usage names a helper"
    print --stderr $"usage: ($verbs | str join '|')"
    exit 1
}

# Serialized: a fast dial starts several at once, and a step that read an older level would undo the others.
def volume-step [step: string]: nothing -> nothing {
    let lock = $env.XDG_RUNTIME_DIR | path join media-key-volume.lock
    let limit = $VOLUME_MAX_PERCENT / 100
    assert ($step =~ '^\d+%[+-]$') $"volume-step: ($step) sets a level instead of stepping"
    assert ($step !~ '^0+%') $"volume-step: ($step) changes nothing"
    assert ($limit > 0) $"volume-step: a limit of ($limit) mutes"
    assert ($limit <= 1) $"volume-step: a limit of ($limit) amplifies"
    assert (($lock | path dirname | path type) == dir) $"volume-step: no runtime dir for ($lock)"
    ^flock $lock wpctl set-volume --limit $limit $SINK $step
}

def "main volume-up" []: nothing -> nothing {
    assert ($VOLUME_STEP_PERCENT in 1..$VOLUME_MAX_PERCENT) $"volume-up: a step of ($VOLUME_STEP_PERCENT)%"
    volume-step $"($VOLUME_STEP_PERCENT)%+"
    ^wpctl set-mute $SINK 0
    volume-osd
}

def "main volume-down" []: nothing -> nothing {
    volume-step $"($VOLUME_STEP_PERCENT)%-"
    volume-osd
}

def "main volume-mute" []: nothing -> nothing {
    ^wpctl set-mute $SINK toggle
    volume-osd
}

def "main mic-mute" []: nothing -> nothing {
    assert ($SOURCE != $SINK) "mic-mute: the mic key would mute the speakers"
    ^wpctl set-mute $SOURCE toggle
    if (node-volume $SOURCE).muted {
        osd {icon: microphone-muted, message: "Mic muted"}
    } else {
        osd {icon: microphone, message: "Mic live"}
    }
}

def "main play-pause" []: nothing -> nothing { media-step playPause play-pause media-play }

def "main next" []: nothing -> nothing { media-step next next media-next }

def "main previous" []: nothing -> nothing { media-step previous previous media-previous }

def "main stop" []: nothing -> nothing { media-step stop stop media-stop }

def "main brightness-up" []: nothing -> nothing {
    assert ($BRIGHTNESS_STEP_PERCENT > 0) $"brightness-up: a step of ($BRIGHTNESS_STEP_PERCENT)% dims"
    brightness-step $BRIGHTNESS_STEP_PERCENT
}

def "main brightness-down" []: nothing -> nothing { brightness-step (0 - $BRIGHTNESS_STEP_PERCENT) }

def "main software-brightness-up" []: nothing -> nothing { software-brightness-step $BRIGHTNESS_STEP_PERCENT }

def "main software-brightness-down" []: nothing -> nothing { software-brightness-step (0 - $BRIGHTNESS_STEP_PERCENT) }

def "main kbd-backlight-up" []: nothing -> nothing { kbd-step {|current, max| [($current + 1) $max] | math min } }

def "main kbd-backlight-down" []: nothing -> nothing { kbd-step {|current, max| [($current - 1) 0] | math max } }

# cycle so the dim step is reachable
def "main kbd-backlight-toggle" []: nothing -> nothing { kbd-step {|current, max| ($current + 1) mod ($max + 1) } }

def "main _ddc-step" [delta: int]: nothing -> nothing {
    assert ($delta != 0) "_ddc-step: a step of 0 changes nothing"
    assert ($MONITOR_BRIGHTNESS | path exists) $"_ddc-step: no ($MONITOR_BRIGHTNESS)"
    let focused = ^hyprctl monitors -j | from json | where focused
    assert (($focused | length) == 1) $"_ddc-step: ($focused | length) focused monitors"
    let monitor = $focused.0.name
    assert ($monitor != "") "_ddc-step: the focused monitor has no name"
    let current = ^$MONITOR_BRIGHTNESS get $monitor | complete | get stdout | str trim

    if $current !~ '^\d+$' { osd {icon: brightness, message: "No brightness control"}; return }

    let next = $current | into int | $in + $delta | [$in 100] | math min | [$in 1] | math max
    assert ($next >= 1) $"_ddc-step: ($next)% turns ($monitor) dark"
    assert ($next <= 100) $"_ddc-step: ($next)%"
    ^$MONITOR_BRIGHTNESS set $monitor $next
    osd {icon: brightness, value: $next}
}
