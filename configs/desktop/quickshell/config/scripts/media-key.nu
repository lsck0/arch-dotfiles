#!/usr/bin/env -S nu --no-config-file

const HERE = path self | path expand | path dirname
use ($HERE | path join lib shell.nu) [SHELL_CONFIG backlight-percent dotfiles-repo shell-call]

const VOLUME_STEP_PERCENT = 5
const VOLUME_MAX_PERCENT = 100
const BRIGHTNESS_STEP_PERCENT = 5
# color-grading.py's BRIGHTNESS_PERCENT_MAX: the matrix scale goes past full
const SOFTWARE_BRIGHTNESS_MAX_PERCENT = 150
const MONITOR_BRIGHTNESS = ($SHELL_CONFIG | path join scripts monitor-brightness.nu)

def osd [shown: record]: nothing -> nothing { shell-call osd present ($shown | to json -r) | complete | ignore }

const SINK = "@DEFAULT_AUDIO_SINK@"
const SOURCE = "@DEFAULT_AUDIO_SOURCE@"

# wpctl's `Volume: 0.45 [MUTED]` as a percent and a mute flag.
def node-volume [node: string]: nothing -> record<percent: int, muted: bool> {
    let line = ^wpctl get-volume $node
    let level = $line | parse -r 'Volume: (?<level>[\d.]+)' | get 0.level | into float
    {percent: ($level * 100 | math round | into int), muted: ($line =~ '\[MUTED\]')}
}

# The level it reached, a muted sink's too: its bar moves under the muted icon.
def volume-osd []: nothing -> nothing {
    let sink = node-volume $SINK
    if not $sink.muted { osd {icon: volume, value: $sink.percent}; return }
    osd {icon: volume-muted, value: $sink.percent, progressText: $"Muted ($sink.percent)%"}
}

def brightness-step [delta: int]: nothing -> nothing {
    if (glob /sys/class/backlight/* | is-empty) {
        # own lock, never ddc-i2c.lock: the called monitor-brightness takes that one, so sharing it would deadlock
        let lock = $env.XDG_RUNTIME_DIR | path join media-key-ddc.lock
        ^flock -n -E 0 $lock $env.CURRENT_FILE _ddc-step $delta
        return
    }

    let sign = if $delta > 0 { "+" } else { "-" }
    brightnessctl -q -c backlight set $"($delta | math abs)%($sign)"
    if (backlight-percent) < 1 { brightnessctl -q -c backlight set 1% }
    osd {icon: brightness, value: (backlight-percent)}
}

# The bar's player through the shell's media target; playerctl's first player while the shell is down or has none.
def media-step [ipc_function: string, playerctl_verb: string, icon: string]: nothing -> nothing {
    let call = shell-call media $ipc_function | complete

    # anything but the handler's json falls back too
    let shown = if $call.exit_code == 0 { try { $call.stdout | from json | select icon title } catch { null } }

    if $shown != null {
        osd {icon: $shown.icon, message: $shown.title}
        return
    }

    let fallback = ^playerctl $playerctl_verb | complete
    if $fallback.exit_code != 0 { osd {icon: $icon, message: "No player"}; return }
    osd {icon: $icon, message: (^playerctl metadata title | complete | get stdout | str trim)}
}

# The color-grading matrix scale, for outputs ddc and the backlight cannot reach.
def software-brightness-step [delta: int]: nothing -> nothing {
    let grading = dotfiles-repo | path join configs desktop color-grading scripts color-grading.py
    let sign = if $delta > 0 { "+" } else { "-" }
    let set = ^$grading set brightness $"($sign)($delta | math abs)" | complete

    if $set.exit_code != 0 { osd {icon: brightness, message: "No color grading"}; return }

    let percent = ^$grading get brightness | str trim | into int
    osd {icon: brightness, value: $percent, max: $SOFTWARE_BRIGHTNESS_MAX_PERCENT, progressText: $"($percent)%"}
}

def kbd-step [next_from: closure]: nothing -> nothing {
    let device = glob /sys/class/leds/*kbd_backlight*/brightness | get 0? | default "" | path dirname | path basename

    if $device == "" { osd {icon: keyboard-backlight-off, message: "No keyboard backlight"}; return }

    let current = brightnessctl -d $device -m get | into int
    let max = brightnessctl -d $device -m max | into int
    let next = do $next_from $current $max
    brightnessctl -q -d $device set $next

    if $next == 0 {
        osd {icon: keyboard-backlight-off, message: "Keyboard light off"}
    } else {
        osd {icon: keyboard-backlight, value: ($next * 100 // $max)}
    }
}

def main []: nothing -> nothing {
    print -e $"usage: (scope commands | where name =~ '^main [a-z]' | get name | str replace 'main ' '' | str join '|')"
    exit 1
}

# Serialized: a fast dial starts several at once, and a step that read an older level would undo the others.
def volume-step [step: string]: nothing -> nothing {
    let lock = $env.XDG_RUNTIME_DIR | path join media-key-volume.lock
    let limit = $VOLUME_MAX_PERCENT / 100
    ^flock $lock wpctl set-volume --limit $limit $SINK $step
}

def "main volume-up" []: nothing -> nothing {
    volume-step $"($VOLUME_STEP_PERCENT)%+"
    wpctl set-mute $SINK 0
    volume-osd
}

def "main volume-down" []: nothing -> nothing {
    volume-step $"($VOLUME_STEP_PERCENT)%-"
    volume-osd
}

def "main volume-mute" []: nothing -> nothing {
    wpctl set-mute $SINK toggle
    volume-osd
}

def "main mic-mute" []: nothing -> nothing {
    wpctl set-mute $SOURCE toggle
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

def "main brightness-up" []: nothing -> nothing { brightness-step $BRIGHTNESS_STEP_PERCENT }

def "main brightness-down" []: nothing -> nothing { brightness-step (0 - $BRIGHTNESS_STEP_PERCENT) }

def "main software-brightness-up" []: nothing -> nothing { software-brightness-step $BRIGHTNESS_STEP_PERCENT }

def "main software-brightness-down" []: nothing -> nothing { software-brightness-step (0 - $BRIGHTNESS_STEP_PERCENT) }

def "main kbd-backlight-up" []: nothing -> nothing { kbd-step {|current, max| [($current + 1) $max] | math min } }

def "main kbd-backlight-down" []: nothing -> nothing { kbd-step {|current, max| [($current - 1) 0] | math max } }

# cycle so the dim step is reachable
def "main kbd-backlight-toggle" []: nothing -> nothing { kbd-step {|current, max| ($current + 1) mod ($max + 1) } }

def "main _ddc-step" [delta: int]: nothing -> nothing {
    let monitor = hyprctl monitors -j | from json | where focused | get 0.name
    let current = ^$MONITOR_BRIGHTNESS get $monitor | complete | get stdout | str trim

    if $current !~ '^\d+$' { osd {icon: brightness, message: "No brightness control"}; return }

    let next = $current | into int | $in + $delta | [$in 100] | math min | [$in 1] | math max
    ^$MONITOR_BRIGHTNESS set $monitor $next
    osd {icon: brightness, value: $next}
}
