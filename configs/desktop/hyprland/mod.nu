# hyprland's lua config, plus platform.lua generated each run from the live monitors and keyboard

use module.nu *
use std/assert
use ../../core/wallust/scripts/palette.nu [
    ACCENT_RATIO ACCENT_SATURATION_MIN ACCENT_VALUE_MIN RADIUS_PX BORDER_PX OPACITY_WINDOW SHADE_CHROME SHADE_CURRENT
    SHADE_HOVER accent-app accent2-from is-light palette-rgb readable-on shade rgb-to-hex vivify
]
use ../../core/wallust/scripts/font.nu [font-load]
use scripts/plugins.nu [plugins-missing plugins-unloaded]
use scripts/reload.nu [hyprland-reload]
use ../cursor/scripts/size.nu [cursor-size]

export const meta = {
    deps: [base/essentials]
    # base/xdg's default apps (SUPER+a, e, n), desktop/cursor's size and desktop/shimeji's enable reach platform.lua
    # core/locale: dot set's keyboard change re-links this module so platform.lua follows localectl's new X11 file
    reads: [base/xdg core/locale desktop/cursor desktop/shimeji]
    packages: {
        pacman: [
            app2unit bemenu-wayland brightnessctl ddcutil grim hyprcursor hypridle hyprland hyprlock hyprpicker
            libnotify mission-center omarchy-share-picker-git pavucontrol playerctl polkit
            qt5-wayland qt6-wayland slurp wayland
            wayland-boomer-git wl-clip-persist wl-clipboard xdg-desktop-portal-gtk xdg-desktop-portal-hyprland
            xdg-desktop-portal-kde xorg-xhost xorg-xrdb xorg-xwayland ydotool
            # uwsm runs the session; its env names ksshaskpass and the kde platform theme
            uwsm ksshaskpass breeze5 plasma5-integration plasma-integration
        ]
    }
    # localectl's keyboard file re-renders platform.lua; app dirs' mtimes change which default app a key starts
    inputs: [
        /etc/X11/xorg.conf.d/00-keyboard.conf
        /usr/share/applications
        /usr/local/share/applications
        /var/lib/flatpak/exports/share/applications
        ~/.local/share/applications
        ~/.local/share/flatpak/exports/share/applications
    ]
}

export const options = {
    monitors: {
        type: list<record>?
        default: null
        doc: (
            "One hl.monitor per output: output (a port, or desc:<description> for one monitor on any port), mode, position, scale, "
            + "vrr (0 off, 1 on, 2 fullscreen, 3 fullscreen games; unset: "
            + "the vrr option); detected from the connected outputs, any other output gets its preferred mode and an auto scale"
        )
        label: "Monitors"
        group: display
        editor: monitors
    }
    main_monitor: {
        type: string?
        default: null
        doc: (
            "The output holding workspace 1, the bar's notifications, steam's toasts and the tablet; detected: the internal panel, "
            + "else the largest, leftmost on a tie"
        )
        label: "Main monitor"
        group: display
        editor: outputs
    }
    bind_workspaces: {
        type: bool
        default: true
        doc: "Each workspace lives on its own monitor (the layout below); off, a workspace opens on the focused monitor"
        label: "Bind workspaces to monitors"
        group: display
        scope: user
    }
    workspaces: {
        type: record?
        default: null
        doc: "Workspace to output; unset: the first ceil(10 / outputs) on the main monitor, the rest split over the others left to right"
        label: "Workspace layout"
        group: display
    }
    xwayland_scale: {
        type: int?
        default: null
        doc: "GDK_SCALE for X11 apps (force_zero_scaling); unset: the main monitor's scale rounded, else 1 on a laptop and 2 elsewhere"
        label: "XWayland scale"
        group: display
        min: 1
        max: 4
    }
    app_workspaces: {
        type: list<record>
        default: []
        doc: ("Homes for apps by window class: {class, workspace, silent, tabbed?}; silent opens them without switching to their "
            + "workspace or focusing them; the tabbed homes of one workspace open as one tab group")
        group: display
        scope: user
    }
    lock_screen: {
        type: string
        default: quickshell
        choices: [quickshell hyprlock]
        doc: "The lock screen hypridle and every lock key start; the other is the fallback"
        label: "Lock screen"
        group: idle
        scope: machine
    }
    monitor_speaker_volume: {
        type: int?
        default: null
        doc: (
            "Every DDC monitor's built-in speaker volume (VCP 0x62), set at session start; 0 silences speakers fed by DisplayPort "
            + "audio, which can pop on wake"
        )
        label: "Monitor speaker volume"
        group: display
        min: 0
        max: 100
        scope: machine
        apply: relogin
    }
    autostart: {
        type: list<record>
        default: []
        doc: (
            "Apps started once per login: {cmd, workspace?, float?, after?}; workspace and float apply to the window the command's "
            + "own process opens; after names a window class whose first window starts this one (an order on a shared workspace)"
        )
        label: "Autostart"
        group: session
        scope: user
        apply: relogin
    }
    pointer_sensitivity: {
        type: float
        default: 0.0
        doc: "libinput pointer acceleration, -1 to 1"
        group: input
        min: -1.0
        max: 1.0
        step: 0.05
        scope: user
    }
    natural_scroll: {type: bool, default: false, doc: "Touchpad content follows the fingers", label: "Natural scrolling", group: input, scope: user}
    left_handed: {type: bool, default: false, doc: "Swaps the primary and secondary mouse buttons", label: "Left-handed", group: input, scope: user}
    accel_profile: {
        type: string
        default: default
        choices: [default adaptive flat]
        doc: "Pointer acceleration; flat turns it off, default is libinput's per device"
        label: "Pointer acceleration"
        group: input
        scope: user
    }
    focus_follows_mouse: {
        type: bool
        default: true
        doc: "Focus moves to the window under the pointer; off, a click focuses"
        label: "Focus follows mouse"
        group: input
        scope: user
    }
    cursor_shake: {
        type: bool
        default: true
        doc: "Shaking the pointer enlarges it (the dynamic-cursors plugin); off, the plugin is neither built nor loaded"
        label: "Shake to find cursor"
        group: input
        scope: user
        apply: relogin
    }
    repeat_rate_hz: {
        type: int
        default: 30
        doc: "Key repeats per second while held"
        label: "Key repeat rate"
        group: input
        min: 1
        max: 100
        scope: user
    }
    repeat_delay_ms: {
        type: int
        default: 400
        doc: "Hold time before a key repeats"
        label: "Key repeat delay"
        group: input
        min: 100
        max: 2000
        step: 50
        scope: user
    }
    numlock: {type: bool, default: true, doc: "Num lock on at login", label: "Num lock", group: input, scope: user}
    tap_to_click: {type: bool, default: true, doc: "A touchpad tap clicks", label: "Tap to click", group: input, scope: user}
    touchpad_scroll_factor: {
        type: float
        default: 0.5
        doc: "Touchpad scroll distance multiplier"
        label: "Touchpad scroll speed"
        group: input
        min: 0.1
        max: 3.0
        step: 0.05
        scope: user
    }
    cursor_hide_s: {
        type: int
        default: 10
        doc: "Idle seconds until the cursor hides, 0 never"
        label: "Hide cursor after"
        group: input
        min: 0
        max: 600
        scope: user
    }
    gaps_in_px: {type: int, default: 4, doc: "Gap between tiled windows", label: "Inner gaps", group: layout, min: 0, max: 64, scope: user}
    border_px: {
        type: int
        default: $BORDER_PX
        doc: "Window border width, the focused window's in the accent gradient"
        label: "Border width"
        group: layout
        min: 0
        max: 16
        scope: user
    }
    gaps_out_px: {
        type: int
        default: 8
        doc: "Gap between tiled windows and the screen edge"
        label: "Outer gaps"
        group: layout
        min: 0
        max: 64
        scope: user
    }
    glass_opacity: {
        type: float
        default: 0.1
        doc: ("Glass: raises every translucent surface (the shell, terminals, the browsers' chrome) above the lowest "
            + "opacity that keeps its text's contrast, so it only ever takes transparency away; the Glass toggle makes "
            + "them solid at once. With Blur off the floor is higher, the backdrop is sharp")
        label: "Glass opacity"
        group: appearance
        min: 0.0
        max: 0.4
        step: 0.01
        scope: user
    }
    blur: {
        type: bool
        default: true
        doc: "Blur behind the glass of windows (terminals, browsers); off with Blur menus on, only the shell and menus blur"
        label: "Blur"
        group: appearance
        scope: user
    }
    blur_menus: {
        type: bool
        default: true
        doc: ("Blur the screen behind an open shell card (its dimmed backdrop), popups and untitled floating X11 windows "
            + "(menus, tooltips), apart from Blur; off, the shell's own surfaces keep their glass while Blur is on")
        label: "Blur menus"
        group: appearance
        scope: user
    }
    shadows: {type: bool, default: true, doc: "Drop shadows under windows", label: "Shadows", group: appearance, scope: user}
    animations: {
        type: bool
        default: true
        doc: "Window, layer and workspace animations; power saver turns them off regardless"
        label: "Animations"
        group: appearance
        scope: user
    }
    vrr: {
        type: string
        default: off
        choices: [off on fullscreen fullscreen_games]
        doc: "Adaptive sync; fullscreen_games: fullscreen video and game windows only"
        label: "Variable refresh rate"
        group: display
    }
    idle_dim_s: {type: int, default: 900, doc: "Idle seconds until the screens dim", label: "Dim after", group: idle, min: 60, scope: user}
    idle_lock_s: {type: int, default: 1200, doc: "Idle seconds until the session locks", label: "Lock after", group: idle, min: 60, scope: user}
    idle_dpms_s: {
        type: int
        default: 2100
        doc: "Idle seconds until the screens go off"
        label: "Screens off after"
        group: idle
        min: 60
        scope: user
    }
    idle_suspend: {
        type: bool
        default: true
        doc: "Suspend after the idle times below; off, idle never suspends"
        label: "Suspend when idle"
        group: idle
        scope: user
    }
    idle_dim_monitors: {
        type: bool
        default: true
        doc: "Idle dim also lowers external monitors over DDC/CI; off, only the panel backlight and keyboard light dim"
        label: "Dim external monitors"
        group: idle
        scope: machine
    }
    idle_suspend_s: {
        type: int
        default: 2400
        doc: "Idle seconds until suspend, unless an agent works or an inhibitor holds"
        label: "Suspend after"
        group: idle
        min: 60
        scope: user
    }
    idle_dim_saver_s: {
        type: int
        default: 300
        doc: "Idle seconds until the screens dim in power saver (a laptop on battery)"
        label: "Dim in power saver after"
        group: idle
        min: 60
        scope: user
    }
    idle_lock_saver_s: {
        type: int
        default: 600
        doc: "Idle seconds until the session locks in power saver"
        label: "Lock in power saver after"
        group: idle
        min: 60
        scope: user
    }
    idle_dpms_saver_s: {
        type: int
        default: 660
        doc: "Idle seconds until the screens go off in power saver"
        label: "Screens off in power saver after"
        group: idle
        min: 60
        scope: user
    }
    idle_suspend_saver_s: {
        type: int
        default: 1800
        doc: "Idle seconds until suspend in power saver"
        label: "Suspend in power saver after"
        group: idle
        min: 60
        scope: user
    }
    screen_shader: {
        type: string?
        default: null
        doc: "Shader each login starts with, a toggle-shader.nu list name (colorblind-correction:deuteranopia)"
        label: "Screen shader at login"
        group: display
        scope: user
        apply: relogin
    }
}

const SHARE_PICKER_COLORS = ".local/state/omarchy/current/theme/colors.toml"
# config/ files link leaves out: the API stub, hypridle.conf, which it renders, and hyprlock.conf, which theme renders
const CONFIG_SKIP = [hl.meta.lua hypridle.conf hyprlock.conf]
const COMMANDS = [dpms.nu lockscreen-stats.nu quickshell-lock-launch.nu screen-dim.nu]
const KEYBOARD_CONF = "/etc/X11/xorg.conf.d/00-keyboard.conf"
const WORKSPACE_COUNT = 10
const TARGET_DPI = {laptop: 150.0, desktop: 110.0}
const MM_PER_INCH = 25.4
const SCALES = [1.0 1.25 1.5 1.666667 2.0 2.5 3.0]
# the width of an output listing no modes
const WIDTH_FALLBACK_PX = 1920
const REFRESH_FLUID_HZ = 50.0
const PLUGINS = path self scripts/plugins.nu
# input.follow_mouse: 1 focuses the window under the pointer, 2 only on a click
const FOLLOW_MOUSE = {on: 1, off: 2}
const VRR_MODES = {off: 0, on: 1, fullscreen: 2, fullscreen_games: 3}
# the blurred backdrop is dimmed under a dark theme's light text and lifted under a light theme's dark text
const BLUR_BRIGHTNESS = {dark: 0.75, light: 1.3}
# hyprlock before the first theme: a black background and its own input field defaults
const HYPRLOCK_FALLBACK = {
    BACKGROUND: "rgb(000000)" SURFACE: "rgb(dddddd)" FOREGROUND: "rgb(000000)" ACCENT: "rgb(111111)"
    CHECK: "rgb(22cc88)" URGENT: "rgb(cc2222)" ROUNDING: -1
}
# system and flatpak desktop entries, after the user's own
const DESKTOP_DIRS = [/var/lib/flatpak/exports/share/applications /usr/local/share/applications /usr/share/applications]

# A Hyprland instance dir whose lock names a running pid; a dead one keeps its dir and socket file behind.
def instance-alive [dir: path]: nothing -> bool {
    assert ($dir != (xdg runtime hypr)) "hyprland: a blank signature names the dir of all instances"
    let pid = try { open --raw ($dir | path join hyprland.lock) | lines | first | str trim } catch { "" }
    $pid != "" and (["/proc" $pid] | path join | path exists) and ($dir | path join .socket.sock | path exists)
}

# Whether a Hyprland runs for this process; adopts the live one when an inherited signature died (crash, relogin).
export def --env hyprland-live []: nothing -> bool {
    let hypr = xdg runtime hypr
    let sig = $env.HYPRLAND_INSTANCE_SIGNATURE? | default ""

    if $sig != "" and (instance-alive ($hypr | path join $sig)) { return true }
    let live = try { ls $hypr } catch { [] } | where type == dir and (instance-alive $it.name) | sort-by modified
        | get --optional name | default [] | last

    if $live == null { return false }
    let display = try { open --raw ($live | path join hyprland.lock) | lines | get 1 | str trim } catch { "" }

    $env.HYPRLAND_INSTANCE_SIGNATURE = $live | path basename
    assert equal ($hypr | path join $env.HYPRLAND_INSTANCE_SIGNATURE) $live "hyprland: hyprctl would look for another instance"
    if $display != "" { $env.WAYLAND_DISPLAY = $display }

    true
}

def --env outputs-live []: nothing -> table {
    if not (hyprland-live) { return [] }
    # disabled outputs too: a docked closed lid turns the panel off, and it must stay the layout's main
    monitors-live --all | sort-by x
}

# The largest mode at the highest rate, fluid ones first: a TV's 4096x2160@24 would beat its 3840x2160@60 on area.
def mode-best [modes: list<string>]: nothing -> string {
    let parsed = $modes | parse --regex '(?<w>\d+)x(?<h>\d+)@(?<hz>[\d.]+)Hz' | into int w h | into float hz
    let fluid = $parsed | where hz >= $REFRESH_FLUID_HZ
    let best = if ($fluid | is-empty) { $parsed } else { $fluid } | sort-by --reverse {|m| [($m.w * $m.h) $m.hz] } | first

    let mode = if $best == null { "preferred" } else { $"($best.w)x($best.h)@($best.hz | math round)" }
    assert ($mode =~ '^(preferred|\d+x\d+@\d+)$') $"mode-best: hyprland reads no mode in ($mode)"
    assert ($best == null or ($parsed | any { $in == $best })) $"mode-best: ($mode) is no mode of the output"
    $mode
}

def scale-for [output: record, width: int]: nothing -> float {
    if $output.physicalWidth <= 0 { return 1.0 }
    assert equal ($SCALES | sort) $SCALES $"scale-for: a tie goes to the smaller scale, the first in ($SCALES)"
    assert ($SCALES.0 >= 1.0) $"scale-for: ($SCALES.0) makes a pixel smaller than itself"

    let target = if $env.FORM_FACTOR == laptop { $TARGET_DPI.laptop } else { $TARGET_DPI.desktop }
    let wanted = $width / ($output.physicalWidth / $MM_PER_INCH) / $target
    $SCALES | sort-by {|s| $s - $wanted | math abs } | first
}

def monitors-detect []: nothing -> list<record> {
    let live = outputs-live
    let rows = $live | reduce --fold {x: 0, rows: []} {|o, acc|
        let mode = mode-best $o.availableModes
        let width = if $mode == "preferred" { $o.width? | default $WIDTH_FALLBACK_PX } else { $mode | split row x | first | into int }
        let scale = scale-for $o $width

        {
            x: ($acc.x + ($width / $scale | math round))
            rows: ($acc.rows | append {output: $o.name, mode: $mode, position: $"($acc.x)x0", scale: $scale})
        }
    } | get rows

    assert equal $rows.output? ($live | get --optional name) "monitors-detect: an output got no row"
    assert equal ($rows.position? | default [] | uniq | length) ($rows | length) $"monitors-detect: two outputs in one place: ($rows | to nuon)"
    $rows
}

def workspaces-split [outputs: list<string>, main: any]: nothing -> record {
    if ($outputs | length) < 2 { return {} }

    let others = $outputs | where $it != $main
    let on_main = $WORKSPACE_COUNT / ($outputs | length) | math ceil
    assert ($on_main < $WORKSPACE_COUNT) $"workspaces-split: nothing left for ($others)"
    let per_other = ($WORKSPACE_COUNT - $on_main) / ($others | length) | math ceil
    assert ($per_other > 0) $"workspaces-split: ($others) get ($per_other) workspaces each"

    let split = 1..$WORKSPACE_COUNT | each {|ws|
        let output = if $ws <= $on_main { $main } else { $others | get (($ws - $on_main - 1) // $per_other) }
        {ws: ($ws | into string), output: $output}
    } | reduce --fold {} {|w, acc| $acc | insert $w.ws $w.output }

    assert equal ($split | columns | length) $WORKSPACE_COUNT $"workspaces-split: a workspace without an output: ($split | to nuon)"
    assert ($split | values | all { $in == $main or $in in $outputs }) $"workspaces-split: an unknown output: ($split | to nuon)"
    $split
}

# the layout core/locale set through localectl: that module owns it, the compositor only follows
def keyboard-read []: nothing -> record {
    assert ($KEYBOARD_CONF in $meta.inputs) $"hyprland: a new layout in ($KEYBOARD_CONF) would not re-plan the module"
    let conf = if ($KEYBOARD_CONF | path exists) { open --raw $KEYBOARD_CONF } else { "" }
    let field = {|xkb| $conf | parse --regex ('"' + $xkb + '"\s+"(?<v>[^"]*)"') | get --optional 0.v }

    {
        layout: (do $field XkbLayout | default us)
        variant: (do $field XkbVariant | default "")
        options: (do $field XkbOptions | default "")
    }
}

def lua-from [value: any]: nothing -> string {
    let type = $value | describe | split row "<" | first
    # a duration or a filesize would print with its unit, which lua reads as a syntax error
    assert ($type in [nothing string record list table bool int float]) $"lua-from: ($type) has no lua form: ($value)"
    match $type {
        "nothing" => "nil"
        "string" => ($value | to json)
        "record" => $"{ ($value | items {|k, v| $'[($k | to json)] = (lua-from $v)' } | str join ', ') }"
        "list" | "table" => $"{ ($value | each { lua-from $in } | str join ', ') }"
        _ => ($value | into string)
    }
}

# Only the live outputs: outside a running Hyprland (a tty, the install chain) nothing lands.
export def detect [cfg: record]: nothing -> record {
    let monitors = monitors-detect
    if ($monitors | is-empty) { return {} }
    let main = monitors-main $monitors
    assert ($main in $monitors.output) $"hyprland: the main monitor ($main) is none of ($monitors.output)"
    {monitors: $monitors, main_monitor: $main}
}

# A default app's desktop entry and short name: the first installed, as xdg-open walks the list; none, no bind.
def app-default [entries: list<string>]: nothing -> any {
    assert ($DESKTOP_DIRS | all { $in in $meta.inputs }) $"hyprland: an app installed into one of ($DESKTOP_DIRS) would get no key"
    assert ("~/.local/share/applications" in $meta.inputs) "hyprland: an own desktop entry would get no key"
    assert ("~/.local/share/flatpak/exports/share/applications" in $meta.inputs) "hyprland: a user's flatpak would get no key"
    let dirs = [(xdg data applications) (xdg data flatpak exports share applications) ...$DESKTOP_DIRS]
    let id = $entries | where {|e| $dirs | any {|d| $d | path join $e | path exists } } | get --optional 0
    if $id == null { return null }

    {desktop: $id, name: ($id | str replace --regex '\.desktop$' '' | split row . | last)}
}

# Set monitors, else detected, drive main pick, workspace split and X11 scale, so a tty apply renders the session's.
def platform-lua [cfg: record]: nothing -> string {
    assert equal ($VRR_MODES | columns) $options.vrr.choices "hyprland: a vrr choice without a mode"
    assert ("default" in $options.accel_profile.choices) "hyprland: libinput's own profile would be passed by the name default"
    assert ($FOLLOW_MOUSE.on != $FOLLOW_MOUSE.off) "hyprland: focus_follows_mouse changes nothing"
    let keys_lua = open --raw config/hyprland_keybindings.lua
    assert ($keys_lua | str contains $"local WORKSPACE_COUNT = ($WORKSPACE_COUNT)\n") "hyprland: other workspaces on the keys than on the outputs"
    let backlight = glob /sys/class/leds/*kbd_backlight* | path basename | get --optional 0
    let monitors = $cfg.monitors | default []
    let main = $cfg.main_monitor | default (monitors-main $monitors)
    let xdg = $cfg.deps."base/xdg"

    let facts = {
        xwayland_scale: ($cfg.xwayland_scale | default (monitors-xwayland-scale $monitors $main $env.FORM_FACTOR) | into string)
        main_monitor: $main
        monitors: $monitors
        # one saved by its description comes and goes: toggle-monitor-scale.nu, on a notebook
        workspaces: (if $cfg.bind_workspaces {
            $cfg.workspaces | default (workspaces-split ($monitors | each { $in.output } | where $it !~ '^desc:') $main)
        } else { {} })
        app_workspaces: $cfg.app_workspaces
        autostart: $cfg.autostart
        monitor_speaker_volume: $cfg.monitor_speaker_volume
        keyboard: (keyboard-read)
        pointer: {
            sensitivity: $cfg.pointer_sensitivity, natural_scroll: $cfg.natural_scroll, left_handed: $cfg.left_handed
            # null leaves the key out: hyprland refuses "" and libinput then picks its own profile
            accel_profile: (if $cfg.accel_profile == default { null } else { $cfg.accel_profile })
            follow_mouse: (if $cfg.focus_follows_mouse { $FOLLOW_MOUSE.on } else { $FOLLOW_MOUSE.off })
        }
        cursor: {shake: $cfg.cursor_shake, size: (cursor-size $cfg.deps?."desktop/cursor"?)}
        mascots: ($cfg.deps?."desktop/shimeji"?.enable? | default false)
        input: {
            repeat_rate: $cfg.repeat_rate_hz, repeat_delay: $cfg.repeat_delay_ms, numlock: $cfg.numlock
            tap_to_click: $cfg.tap_to_click, scroll_factor: $cfg.touchpad_scroll_factor, cursor_hide_s: $cfg.cursor_hide_s
        }
        look: {
            gaps_in: $cfg.gaps_in_px, gaps_out: $cfg.gaps_out_px, blur: $cfg.blur, blur_menus: $cfg.blur_menus
            shadows: $cfg.shadows, animations: $cfg.animations
        }
        vrr: ($VRR_MODES | get $cfg.vrr)
        apps: {browser: (app-default $xdg.browser), file_manager: (app-default $xdg.file_manager), editor: (app-default $xdg.editor)}
        kbd_backlight: $backlight
    }

    let missing = lua-reads platform | where $it not-in ($facts | columns)
    assert equal $missing [] "hyprland: the lua config reads facts platform.lua lacks"
    assert (($facts.xwayland_scale | into int) >= 1) $"hyprland: GDK_SCALE=($facts.xwayland_scale)"
    assert ($facts.cursor.size > 0) $"hyprland: a cursor of ($facts.cursor.size) px"
    $"return (lua-from $facts)\n"
}

# The keys the lua config takes from one of the generated records.
def lua-reads [record: string]: nothing -> list<string> {
    let reads = glob config/*.lua | each { open --raw $in | parse --regex ('\b' + $record + '\.(?<key>\w+)') | get key } | flatten | uniq
    assert ($reads | is-not-empty) $"lua-reads: no config file reads ($record)"
    # the comments name the file itself
    $reads | where $it != lua
}

# Tab strip and title bars: the theme's background, the focused tab one shade off, text raised to TEXT_RATIO on each.
def bar-colors []: nothing -> record {
    let p = palette-rgb "hyprland bars"
    if $p == null { return {} }

    let active = $p.bg | shade $SHADE_HOVER
    let hex = {|c| $c | rgb-to-hex | $"rgb\(($in)\)" }
    # the shell's focus colours (Commons/Palette.js conditionPalette): the focused window's border, a locked group's
    let accent = $p.c4 | vivify $ACCENT_SATURATION_MIN $ACCENT_VALUE_MIN | readable-on $p.bg --ratio $ACCENT_RATIO

    let colors = {
        accent: (do $hex $accent), accent2: (do $hex (accent2-from $p $accent $p.bg))
        bar_bg: (do $hex $p.bg), bar_text: (do $hex ($p.fg | readable-on $p.bg))
        tab_active_bg: (do $hex $active), tab_active_text: (do $hex ($p.fg | readable-on $active))
        blur_brightness: (if ($p.bg | is-light) { $BLUR_BRIGHTNESS.light } else { $BLUR_BRIGHTNESS.dark })
    }
    let unread = $colors | reject blur_brightness | values | where $it !~ '^rgb\([0-9a-fA-F]{6}\)$'
    assert equal $unread [] "bar-colors: hyprland_windows.lua fades no other form"
    assert ($BLUR_BRIGHTNESS.dark < $BLUR_BRIGHTNESS.light) "bar-colors: the backdrop is dimmed under dark text"
    $colors
}

# hyprlock, the fallback locker, in the bar's colours: text raised on its field, the accent on the background
def hyprlock-values []: nothing -> record {
    let font = {FONT: (font-load).family}
    let p = palette-rgb "hyprlock"
    if $p == null { return ($HYPRLOCK_FALLBACK | merge $font) }

    let surface = $p.bg | shade $SHADE_HOVER
    let accent = $p.c4 | accent-app | readable-on $p.bg --ratio $ACCENT_RATIO
    let hex = {|c| $c | rgb-to-hex | $"rgb\(($in)\)" }

    let values = {
        BACKGROUND: (do $hex $p.bg), SURFACE: (do $hex $surface), FOREGROUND: (do $hex ($p.fg | readable-on $surface))
        ACCENT: (do $hex $accent), CHECK: (do $hex $accent), URGENT: (do $hex ($p.c1 | readable-on $surface --ratio $ACCENT_RATIO))
        ROUNDING: $RADIUS_PX
    } | merge $font
    let wanted = $HYPRLOCK_FALLBACK | merge $font | columns
    assert equal ($values | columns) $wanted "hyprlock-values: themed and unthemed fill different placeholders"
    assert ($values.FONT !~ '\n') $"hyprlock-values: ($values.FONT) breaks its line"
    $values
}

def style-record [cfg: record]: nothing -> record {
    let font = font-load
    assert ($OPACITY_WINDOW <= 1.0) $"style-record: a window opacity of ($OPACITY_WINDOW)"
    assert ($font.ui_size > 0) $"style-record: tab titles in ($font.ui_size) px"

    let colors = bar-colors
    let style = {
        rounding: $RADIUS_PX, border: $cfg.border_px, opacity_window: $OPACITY_WINDOW
        font: $font.family, font_size: $font.ui_size
    } | merge $colors
    # before the first theme the lua falls back to wal's slots
    let missing = if $colors == {} { [] } else { lua-reads style | where $it not-in ($style | columns) }
    assert equal $missing [] "hyprland: the lua config reads styles style.lua lacks"
    $style
}

# hypridle.conf: no idle_suspend drops the suspend listeners, no idle_dim_monitors leaves DDC/CI monitors undimmed.
def hypridle-conf [cfg: record]: nothing -> string {
    let text = open --raw config/hypridle.conf | text-render {
        DIM_S: $cfg.idle_dim_s LOCK_S: $cfg.idle_lock_s DPMS_S: $cfg.idle_dpms_s
        SUSPEND_S: $cfg.idle_suspend_s DIM_SAVER_S: $cfg.idle_dim_saver_s LOCK_SAVER_S: $cfg.idle_lock_saver_s
        DPMS_SAVER_S: $cfg.idle_dpms_saver_s SUSPEND_SAVER_S: $cfg.idle_suspend_saver_s
        DIM_FLAGS: (if $cfg.idle_dim_monitors { "" } else { " --no-ddc" })
    }

    assert ($text !~ '@[A-Z_]+@') "hypridle-conf: a placeholder no option fills"
    if $cfg.idle_suspend { return $text }

    let kept = $text | parse --regex '(?ms)(?<block>^listener \{\n.*?^\}\n\n?)' | get block
        | where $it =~ 'on-timeout = systemctl suspend' | reduce --fold $text {|block, acc| $acc | str replace $block "" }
        | str trim --right | $"($in)\n"

    assert ($kept !~ '(?m)^\s*on-timeout = systemctl suspend') "hypridle-conf: idle still suspends with idle_suspend off"
    let locks = {|conf| $conf | lines | where $it =~ 'on-timeout = loginctl lock-session' | length }
    assert ((do $locks $kept) > 0) "hypridle-conf: idle never locks"
    assert equal (do $locks $kept) (do $locks $text) "hypridle-conf: a lock listener went with the suspend ones"
    $kept
}

export def link [cfg: record] {
    let dir = xdg config hypr
    let config = ls config | where type == file | get name | path basename
    assert equal ($CONFIG_SKIP | where $it not-in $config) [] "hyprland: a renamed file, now linked beside its rendered form"
    let entry = open --raw config/hyprland.lua
    let unloaded = $config | where $it =~ '^hyprland_' | path parse | get stem | where {|stem| $entry !~ $'"($stem)"' }
    assert equal $unloaded [] "hyprland: hyprland.lua loads no such module"
    let run = $config | each { open --raw $"config/($in)" | parse --regex '~/\.config/hypr/(?<name>[\w-]+\.nu)' | get name } | flatten | uniq
    assert equal ($run | where $it not-in $COMMANDS) [] "hyprland: the config runs a script that is not installed"
    assert equal $options.lock_screen.default quickshell "hyprland: quickshell-lock-launch.nu falls back to the default"
    assert (open --raw scripts/quickshell-lock-launch.nu | str contains "path join hypr locker") "hyprland: nothing reads the locker file"
    let uwsm_env = open --raw config/uwsm/env
    assert ($uwsm_env | str contains 'export DOTFILES="@DOTFILES@"') "hyprland: the session's commands expand an unset DOTFILES"

    let files = [
        (files-into $dir ...(ls config | where type == file and ($it.name | path basename) not-in $CONFIG_SKIP | get name))
        (glob config/shaders/* | each {|f| file-copy $f ($dir | path join shaders ($f | path basename)) })
        ($COMMANDS | each {|f| file-copy $"scripts/($f)" ($dir | path join $f) --mode 755 })
        (unit-enable hypridle.service --now)
        (file-text ($dir | path join platform.lua) (platform-lua $cfg) --generated)
        # read by quickshell-lock-launch.nu on every lock
        (file-text ($dir | path join locker) $"($cfg.lock_screen)\n" --generated)
        # read by toggle-shader.nu's reapply when this login has picked none
        (if $cfg.screen_shader != null { file-text ($dir | path join shader) $"($cfg.screen_shader)\n" --generated })
    ] | decls-flatten
    let targets = $files | get --optional target | compact
    assert equal ($targets | uniq --repeated) [] "hyprland: two files with one target"

    # hyprland's own reload on a write drops the shader: one reload after every changed file restores it
    let reload = then-step reload
    let files = $files | each {|d| if $d.kind == file { $d | merge {then: $reload} } else { $d } }

    # hypridle never rereads its config: a restart applies new idle times, no hyprland reload needed
    let idle = file-text ($dir | path join hypridle.conf) (hypridle-conf $cfg) --then (unit-restart hypridle.service --if-running)
    let build = $cfg.cursor_shake and (plugins-missing | is-not-empty)
    let live = hyprland-live
    # its idle policy drives hyprctl and the quickshell lock, so it stays out of the plasma session
    let idle_unit = dropin hypridle.service services/10-hyprland.conf
    let uwsm = xdg config uwsm

    [
        $files
        $idle
        $idle_unit
        # the session's environment, read by uwsm at the next login
        (file-render config/uwsm/env ($uwsm | path join env) {DOTFILES: $env.DOTFILES})
        (files-into $uwsm config/uwsm/env-hyprland)
        # offline only the build waits: plugins built earlier still load
        (if $build { step plugins-build --network })
        (if $build or ($cfg.cursor_shake and $live and (plugins-unloaded | is-not-empty)) { step plugins-load })
        (mission-center-first-run)
    ]
}

# mission center (SUPER+SHIFT+t) opens a first-run dialog over its window until that dialog's own Close button is
# pressed; libadwaita hands the window's close request (SUPER+q) to the open dialog, so the window stays up
const MISSION_CENTER_SCHEMA = "io.missioncenter.MissionCenter"

def mission-center-first-run []: nothing -> oneof<record, nothing> {
    assert ("mission-center" in $meta.packages.pacman) "hyprland: the first-run key of an app no package here brings"
    let seen = ^gsettings get $MISSION_CENTER_SCHEMA first-time-running | complete
    # no schema until the package is installed
    if $seen.exit_code != 0 { return null }
    exec mission-center-first-run [gsettings set $MISSION_CENTER_SCHEMA first-time-running "false"] --done=(($seen.stdout | str trim) == "false")
}

export def plugins-build []: nothing -> nothing {
    assert (open --raw $PLUGINS | str contains 'def "main build"') $"hyprland: ($PLUGINS) without a verb would build and load"
    ^$PLUGINS build
}

export def plugins-load []: nothing -> nothing {
    assert (open --raw $PLUGINS | str contains 'def "main load"') $"hyprland: ($PLUGINS) lost its verb load"
    ^$PLUGINS load
}

export def update [cfg: record]: nothing -> nothing { if $cfg.cursor_shake { plugins-build; plugins-load } }

export def --env reload []: nothing -> nothing { if (hyprland-live) { hyprland-reload } }

# xdph's share picker: mode from the theme's light flag, its raised surfaces one shade off the background
def share-picker-colors []: nothing -> any {
    let p = palette-rgb "share picker"
    if $p == null { return null }

    let colors = {
        background: $p.bg, foreground: $p.fg, muted: $p.c8, accent: $p.c4
        lighter_background: ($p.bg | shade $SHADE_CHROME), selection: ($p.bg | shade $SHADE_CURRENT)
    } | update cells { rgb-to-hex --prefix "#" }
    assert ($colors | values | all { $in =~ '^#[0-9a-fA-F]{6}$' }) $"share-picker-colors: not #rrggbb: ($colors | to nuon)"
    {mode: (if ($p.bg | is-light) { "light" } else { "dark" })} | merge $colors | to toml
}

# style.lua and hyprlock.conf carry the font and the bar colours, both theme inputs
export def theme [cfg: record, wallpaper: string] {
    let picker = share-picker-colors
    assert (not ($SHARE_PICKER_COLORS | str starts-with "/")) $"hyprland: ($SHARE_PICKER_COLORS) is not relative to the home"
    let hyprlock = file-render config/hyprlock.conf (xdg config hypr hyprlock.conf) (hyprlock-values) --generated
    assert ($hyprlock.content !~ '@[A-Z_]+@') "hyprland: a placeholder of hyprlock.conf no colour fills"

    [
        (file-text (xdg config hypr style.lua) $"return (lua-from (style-record $cfg))\n" --generated)
        # hyprlock reads it at every start, no reload
        $hyprlock
        # omarchy-share-picker reads ~/.local/state literally, whatever XDG_STATE_HOME says
        (if $picker != null { file-text ($nu.home-dir | path join $SHARE_PICKER_COLORS) $picker --generated })
        (step reload)
    ]
}
