use std/assert
use module.nu *
use ../../core/wallust/scripts/palette.nu [opacity-boost]

export const meta = {
    deps: [desktop/hyprland]
    packages: {
        pacman: [
            cava imagemagick libqalculate pipewire-audio python-gobject qrencode qt6-shadertools quickshell udisks2 websocat
            wtype zenity
        ]
    }
}

# what the bar options' entries name: plugins/bar/widgets/<name>.qml, BarSection aside (desktop.test.nu)
export const BAR_WIDGETS = [
    Agents AppMenu AudioIO Clock Discord Display Drives Exit Fluxer Homelab Indicators KeyboardLayout Media
    Network Notifications Obs Separator Submap System Tray Weather Workspaces
]

export const options = {
    pomodoro_focus_min: {
        type: int
        default: 25
        doc: "Minutes of one focus block"
        label: "Focus"
        group: pomodoro
        min: 1
        max: 180
        apply: live
        scope: user
    }
    pomodoro_break_min: {
        type: int
        default: 5
        doc: "Minutes of the short break after a focus block"
        label: "Break"
        group: pomodoro
        min: 1
        max: 60
        apply: live
        scope: user
    }
    pomodoro_long_break_min: {
        type: int
        default: 15
        doc: "Minutes of the long break after the last focus block of a round"
        label: "Long break"
        group: pomodoro
        min: 1
        max: 120
        apply: live
        scope: user
    }
    pomodoro_cycles: {
        type: int
        default: 4
        doc: "Focus blocks before a long break"
        label: "Cycles"
        group: pomodoro
        min: 1
        max: 12
        apply: live
        scope: user
    }
    clipboard_history_max_age_h: {
        type: int
        default: 12
        doc: "Hours a copied text or image stays in the clipboard history"
        label: "Keep history for"
        group: clipboard
        min: 1
        max: 168
        apply: live
        scope: user
    }
    bar_left: {
        type: list<string>
        default: [AppMenu Workspaces Submap]
        doc: "Widgets on the left of the main bar, by plugins/bar/widgets name"
        label: "Left"
        group: bar
        choices: $BAR_WIDGETS
        ordered: true
        apply: live
        scope: user
    }
    bar_center: {
        type: list<string>
        default: [Clock Weather Media Obs Discord Fluxer]
        doc: "Widgets in the middle of the main bar"
        label: "Center"
        group: bar
        choices: $BAR_WIDGETS
        ordered: true
        apply: live
        scope: user
    }
    bar_right: {
        type: list<string>
        default: [Tray Separator Agents Homelab System Drives Network Display AudioIO Notifications KeyboardLayout Indicators Exit]
        doc: "Widgets on the right of the main bar"
        label: "Right"
        group: bar
        choices: $BAR_WIDGETS
        ordered: true
        apply: live
        scope: user
    }
    bar_secondary_left: {
        type: list<string>
        default: [AppMenu Workspaces Submap]
        doc: "Widgets on the left of every other screen's bar"
        label: "Other screens left"
        group: bar
        choices: $BAR_WIDGETS
        ordered: true
        apply: live
        scope: user
    }
    bar_secondary_center: {
        type: list<string>
        default: []
        doc: "Widgets in the middle of every other screen's bar"
        label: "Other screens center"
        group: bar
        choices: $BAR_WIDGETS
        ordered: true
        apply: live
        scope: user
    }
    bar_secondary_right: {
        type: list<string>
        default: []
        doc: "Widgets on the right of every other screen's bar"
        label: "Other screens right"
        group: bar
        choices: $BAR_WIDGETS
        ordered: true
        apply: live
        scope: user
    }
    notification_low_s: {
        type: int
        default: 5
        doc: "Seconds a low urgency popup stays at least"
        label: "Low popup"
        group: notifications
        min: 1
        max: 120
        apply: live
        scope: user
    }
    notification_normal_s: {
        type: int
        default: 8
        doc: "Seconds a normal popup stays at least; critical ones stay until dismissed"
        label: "Normal popup"
        group: notifications
        min: 1
        max: 120
        apply: live
        scope: user
    }
    notification_max_s: {
        type: int
        default: 30
        doc: "Seconds a popup stays at most, whatever its sender asks"
        label: "Popup at most"
        group: notifications
        min: 1
        max: 600
        apply: live
        scope: user
    }
    notification_history_max: {
        type: int
        default: 30
        doc: "Notifications kept in the history"
        label: "History"
        group: notifications
        min: 1
        max: 500
        apply: live
        scope: user
    }
    fx_glow: {
        type: float
        default: 0.12
        doc: "Accent glow around text and edges"
        label: "Glow"
        group: appearance
        min: 0.0
        max: 1.0
        step: 0.01
        apply: live
        scope: user
    }
    fx_scanlines: {
        type: float
        default: 0.0
        doc: "Opacity of the scanline overlay"
        label: "Scanlines"
        group: appearance
        min: 0.0
        max: 0.3
        step: 0.01
        apply: live
        scope: user
    }
    fx_matrix_rain: {
        type: float
        default: 0.5
        doc: "Glyph rain on the lock screen"
        label: "Matrix rain"
        group: lock
        min: 0.0
        max: 1.0
        step: 0.05
        apply: live
        scope: user
    }
    fx_corner_brackets: {
        type: bool
        default: true
        doc: "Corner brackets on panels and cards"
        label: "Corner brackets"
        group: appearance
        apply: live
        scope: user
    }
    fx_motion: {
        type: bool
        default: true
        doc: "Shell animations: glitch, shake, reveals, typing; off as under the power saver"
        label: "Motion"
        group: appearance
        apply: live
        scope: user
    }
    fx_glitch: {
        type: bool
        default: true
        doc: "Glitch flash on lock, unlock and launch"
        label: "Glitch"
        group: lock
        apply: live
        scope: user
    }
    desktop_quote: {
        type: bool
        default: true
        doc: "Daily quote on the wallpaper"
        label: "Quote"
        group: desktop
        apply: live
        scope: user
    }
    desktop_quotes_file: {
        type: path?
        default: null
        doc: "JSON list of {text, author} to draw the daily quote from instead of the built-in one"
        label: "Quotes file"
        group: desktop
        apply: live
        scope: user
    }
    desktop_agenda: {
        type: bool
        default: true
        doc: "Tasks, reminders, events and the pomodoro on the wallpaper"
        label: "Agenda"
        group: desktop
        apply: live
        scope: user
    }
    desktop_privacy_blur: {
        type: bool
        default: false
        doc: "Blur the agenda and notes on the wallpaper past reading, as while streaming or recording"
        label: "Hide agenda and notes"
        group: desktop
        apply: live
        scope: user
    }
    lock_show_media: {
        type: bool
        default: true
        doc: "Playing track on the lock screen"
        label: "Media"
        group: lock
        apply: live
        scope: user
    }
    lock_show_notifications: {
        type: bool
        default: true
        doc: "Unread notifications on the lock screen"
        label: "Notifications"
        group: lock
        apply: live
        scope: user
    }
    sounds: {
        type: bool
        default: true
        doc: "Chimes for alerts, reminders and pomodoro phases"
        label: "Sounds"
        group: notifications
        apply: live
        scope: user
    }
    notification_position: {
        type: string
        default: right
        doc: "Corner of the screen popups stack in, below the bar"
        label: "Popup corner"
        group: notifications
        choices: [right left]
        apply: live
        scope: user
    }
    weather_units: {
        type: string
        default: metric
        doc: "Units of the weather widget"
        label: "Units"
        group: weather
        choices: [metric imperial]
        apply: live
        scope: user
    }
    weather_location_sources: {
        type: list<string>
        default: [geoclue timezone ipgeo]
        doc: "Where weather looks for the location, in order, when none is pinned; geoclue and ipgeo ask online services"
        label: "Location sources"
        group: weather
        choices: [geoclue timezone ipgeo]
        apply: live
        scope: user
    }
    clock_zones: {
        type: list<string>
        default: [
            "NA West=America/Los_Angeles" "NA Central=America/Chicago" "NA East=America/New_York" "UK=Europe/London"
            "Central EU=Europe/Berlin" "NZ=Pacific/Auckland" "JP=Asia/Tokyo"
        ]
        doc: "World clocks in the clock panel: an IANA zone, or label=zone"
        label: "World clocks"
        group: clock
        apply: live
        scope: user
    }
    bar_spectrum: {
        type: bool
        default: true
        doc: "Audio spectrum behind the bar's media widget"
        label: "Media spectrum"
        group: bar
        apply: live
        scope: user
    }
    tray_default: {
        type: string
        default: drawer
        doc: "Where a tray icon sits until it is pinned, hidden or put back by hand: the drawer, pinned, or hidden"
        label: "Tray icons"
        group: bar
        choices: [drawer pinned hidden]
        apply: live
        scope: user
    }
    electricity_price_per_kwh: {
        type: float
        default: 0.35
        doc: "Euro per kWh, for the power and energy cost in the system panel"
        label: "Electricity price"
        group: system
        min: 0.0
        max: 5.0
        step: 0.01
        apply: live
        scope: user
    }
    agent_usage_limits: {
        type: bool
        default: true
        doc: "Rate-limit bars in the agents widget; each refresh sends a one-token request on your Claude plan"
        label: "Agent limits"
        group: system
        apply: live
        scope: user
    }
}

const CONFIG_NAME = "quickshell"
# pomodoro.json's keys and the options behind them; pomodoro.json carries the map too, for pomodoro.nu's set
export const POMODORO_OPTIONS = {focus: pomodoro_focus_min, break: pomodoro_break_min, long: pomodoro_long_break_min, cycles: pomodoro_cycles}
# prefs.json's keys and the options behind them; Prefs.qml keeps a fallback copy of their defaults (desktop.test.nu)
export const PREFS_OPTIONS = {
    motion: fx_motion
    glitch: fx_glitch
    desktopQuote: desktop_quote
    desktopQuotesFile: desktop_quotes_file
    desktopAgenda: desktop_agenda
    desktopBlur: desktop_privacy_blur
    lockMedia: lock_show_media
    lockNotifications: lock_show_notifications
    sounds: sounds
    notificationPosition: notification_position
    notificationLowSeconds: notification_low_s
    notificationNormalSeconds: notification_normal_s
    notificationMaxSeconds: notification_max_s
    notificationHistoryMax: notification_history_max
    clipboardMaxAgeHours: clipboard_history_max_age_h
    weatherUnits: weather_units
    weatherSources: weather_location_sources
    clockZones: clock_zones
    barSpectrum: bar_spectrum
    trayDefault: tray_default
    agentLimits: agent_usage_limits
    electricityPricePerKwh: electricity_price_per_kwh
}
const SKIP = [.qmllint.ini .gitignore dotfiles-settings.desktop theme.json]
const SKIP_PATTERN = '(__pycache__|\.log$|\.qsb$|\.test\.(nu|sh)$)'
const UNIT = "quickshell.service"
# the helpers a keybind, a skill or a terminal runs by name, under this prefix; the shell calls the rest by path
const COMMAND_PREFIX = "qs-"
const COMMANDS = [
    config/scripts/capture.nu config/scripts/media-key.nu config/scripts/monitor-brightness.nu config/scripts/reminder.nu
    config/scripts/wallpaper-picker.nu
]
# files that define types: hot reload fails on one the running shell never loaded ("<Name> is not a type")
const TYPE_EXTENSIONS = [qml js]
const TYPE_FILES = [qmldir]
# what nu's nanoseconds still hold, in seconds
const EPOCH_S_MAX = 9_223_372_036

# The tree's home, ~/.config/quickshell unless XDG_CONFIG_HOME moves it.
def shell-path [...parts: string]: nothing -> path {
    assert ($parts | all {|part| not ($part | str starts-with "/") }) $"shell-path: ($parts | str join ' ') leaves the tree"
    xdg config $CONFIG_NAME ...$parts
}

# One generated json beside the tree, rewritten whole on every link and live option change.
def json-generated [name: string, value: record]: nothing -> record {
    assert ($name | str ends-with ".json") $"json-generated: the shell opens ($name) as json"
    assert ($name not-in $SKIP) $"json-generated: ($name) has a generator of its own"
    assert ($value | is-not-empty) $"json-generated: ($name) would leave the shell on its fallbacks"
    assert (not (["config" $name] | path join | path exists)) $"json-generated: link copies the tree's own ($name) over it"
    file-text (shell-path $name) $"($value | to json --raw)\n" --generated
}

# the lengths plus their option bounds, so the pomodoro steppers never step past what dot set accepts, and the options
# behind them, which pomodoro.nu set stores into
def pomodoro-config [cfg: record]: nothing -> record {
    assert ($POMODORO_OPTIONS | values | all { $in in $options }) $"pomodoro-config: no such option: ($POMODORO_OPTIONS | to nuon)"
    let config = $POMODORO_OPTIONS | update cells {|option| $cfg | get $option }
    let bounds = $POMODORO_OPTIONS | update cells {|option| $options | get $option | select min max }
    let open_ended = $bounds | items {|key, bound| if $bound.min == null or $bound.max == null { $key } } | compact
    assert ($open_ended | is-empty) $"pomodoro-config: a stepper without an end: ($open_ended | to nuon)"
    assert ($bounds | values | all { $in.min > 0 }) $"pomodoro-config: a phase of no length: ($bounds | to nuon)"
    let outside = $config | items {|key, value| let bound = $bounds | get $key; if $value < $bound.min or $value > $bound.max { $key } } | compact
    assert ($outside | is-empty) $"pomodoro-config: outside its bounds: ($outside | to nuon) of ($config | to nuon)"
    json-generated pomodoro.json ($config | insert bounds $bounds | insert options $POMODORO_OPTIONS)
}

def bar-config [cfg: record]: nothing -> record {
    let widgets = [left center right] | each {|side| [($cfg | get $"bar_($side)") ($cfg | get $"bar_secondary_($side)")] } | flatten | flatten
    let missing = $widgets | uniq | where { not ($"config/plugins/bar/widgets/($in).qml" | path exists) }
    assert ($missing | is-empty) $"bar-config: widgets without a file: ($missing | to nuon)"
    json-generated bar.json {
        bar: {left: $cfg.bar_left, center: $cfg.bar_center, right: $cfg.bar_right}
        barSecondary: {left: $cfg.bar_secondary_left, center: $cfg.bar_secondary_center, right: $cfg.bar_secondary_right}
    }
}

# the shell's other options in one file: QML reads it through the Prefs singleton, the nu helpers open it
def prefs-config [cfg: record]: nothing -> record {
    let behind = $PREFS_OPTIONS | values
    assert ($behind | all { $in in $options }) $"prefs-config: no such option among ($behind | to nuon)"
    assert (($behind | uniq) == $behind) "prefs-config: one option under two keys, a change could reach only one"
    json-generated prefs.json ($PREFS_OPTIONS | update cells {|option| $cfg | get $option })
}

# the fx section in theme.json's key order; the repo copy holds the knobs that are no option
def theme-config [cfg: record]: nothing -> record {
    let theme = open config/theme.json

    let fx = {
        glowStrength: $cfg.fx_glow
        scanlineOpacity: $cfg.fx_scanlines
        ...($theme.fx | select scanlineSpacing)
        cornerBrackets: $cfg.fx_corner_brackets
        matrixRain: $cfg.fx_matrix_rain
        opacityBoost: (opacity-boost $cfg --shell)
    }

    let lost = $theme.fx | columns | where $it not-in $fx
    assert ($lost | is-empty) $"theme-config: knobs of theme.json that never reach the shell: ($lost | to nuon)"
    assert ("theme.json" in $SKIP) "theme-config: the tree's copy would overwrite the options"
    file-text (shell-path theme.json) $"($theme | update fx $fx | to json --indent 2)\n" --in-place
}

# Whether a copy defines QML types the running shell would have to load anew.
def type-file [name: string]: nothing -> bool {
    assert ($name != "") "type-file: no name"
    ($name | path basename) in $TYPE_FILES or ($name | path parse | get extension) in $TYPE_EXTENSIONS
}

# Whether a copy is a `.pragma library` script: the engine imports it once, so hot reload keeps its old code
def library-js [src: path]: nothing -> bool {
    assert ($src | path exists) $"library-js: no ($src), it would count as no library"
    ($src | path parse | get extension) == "js" and (open --raw $src | lines | first 5 | any { str trim | $in == ".pragma library" })
}

# Whether a copy changes its file's inline component names: hot reload keeps the old compiled ones and fails with
# "<Name> is not a type" until restart.nu restarts the shell
def components-changed [src: path, dest: path]: nothing -> bool {
    assert ($src != $dest) $"components-changed: ($src) compared with itself"
    assert ($src | path exists) $"components-changed: no ($src), it would count as unchanged"
    if ($src | path parse | get extension) != "qml" or not ($dest | path exists) { return false }
    let names = {|f| open --raw $f | lines | parse --regex '^\s*component\s+(?<name>\w+)\s*:' | get name | sort }
    (do $names $src) != (do $names $dest)
}

# When the running shell started, in unix seconds; null while it is down.
def unit-started []: nothing -> oneof<int, nothing> {
    let unit = ^systemctl --user show --property ActiveState,ActiveEnterTimestamp --timestamp=unix $UNIT | lines
        | parse "{key}={value}" | transpose --header-row --as-record
    if $unit.ActiveState? != "active" or ($unit.ActiveEnterTimestamp? | default "") == "" { return null }
    let started = $unit.ActiveEnterTimestamp | str replace "@" "" | into int
    assert ($started > 0) $"unit-started: active since ($started)"
    $started
}

# Whether the shell running since `started` failed its last reload: it keeps serving the tree it loaded before, so a
# copy that leaves its own files unchanged would never reach it
def reload-failed [started: int]: nothing -> bool {
    assert ($started > 0) $"reload-failed: started ($started), the journal of every past shell would count"
    let last = ^journalctl --user --unit $UNIT --since $"@($started)" --output cat --no-pager --quiet | lines
        | where {|l| $l =~ 'Configuration Loaded|Failed to load configuration' } | last 1

    ($last | is-not-empty) and ($last.0 =~ 'Failed to load')
}

# Written by restart-due, so the note repeats on every apply until the unit has started after it.
def restart-mark []: nothing -> path {
    let mark = xdg state quickshell restart-due
    assert (not ($mark | str starts-with $"(shell-path)/")) $"restart-mark: ($mark) is in the watched tree"
    $mark
}

# Whether a restart-due note written after the shell started at `started` still waits for a restart.
def restart-pending [started: int]: nothing -> bool {
    assert ($started < $EPOCH_S_MAX) $"restart-pending: ($started) is no epoch in seconds, no note would ever be newer"
    assert ($started > 0) $"restart-pending: started ($started), every old note would still wait"
    let mark = restart-mark
    ($mark | path exists) and ((ls $mark | get 0.modified | into int) // 1_000_000_000) >= $started
}

# Why the running shell needs a restart before any copy, "" for none; a shell that is down loads the whole tree on start.
def restart-reason []: nothing -> string {
    let started = unit-started
    if $started == null { return "" }
    if (reload-failed $started) { return "its last reload failed" }
    if (restart-pending $started) { "files an earlier apply copied need it" } else { "" }
}

# the generated json beside the tree, written by link and on a live option change
def generated [cfg: record]: nothing -> list {
    let written = ($PREFS_OPTIONS | values) ++ ($POMODORO_OPTIONS | values)
    let idle = $options | columns | where { $in not-in $written and $in !~ '^(fx_.+|bar_(secondary_)?(left|center|right))$' }
    assert ($idle | is-empty) $"generated: options no file carries: ($idle | to nuon)"
    let files = [(pomodoro-config $cfg) (bar-config $cfg) (prefs-config $cfg) (theme-config $cfg)]
    let targets = $files | get target
    assert (($targets | uniq) == $targets) $"generated: two files for one path: ($targets | to nuon)"
    assert ($targets | all { str starts-with $"(shell-path)/" }) $"generated: outside the tree: ($targets | to nuon)"
    $files
}

export def link [cfg: record] {
    let dir = shell-path
    let files = ls --long ...(glob --no-dir config/**/*) | update name { path relative-to ($env.PWD | path join config) }
        | where {|f| ($f.name | path basename) not-in $SKIP and $f.name !~ $SKIP_PATTERN }
    assert ("shell.qml" in $files.name) $"link: no shell.qml among the ($files | length) files of the tree"
    assert ($"services/($UNIT)" | path exists) $"link: every restart check asks for ($UNIT), nothing installs it"
    assert ($TYPE_EXTENSIONS | all { not ($in | str starts-with ".") }) $"link: path parse gives no dot, ($TYPE_EXTENSIONS | to nuon) never match"
    let stay = [notification_low_s notification_normal_s notification_max_s] | each {|name| $options | get $name | get default }
    assert ($stay == ($stay | sort)) $"link: by default the more urgent popup leaves first: ($stay | to nuon) s"
    assert ($files | all { $in.name !~ '^/|(^|/)\.\.(/|$)' }) "link: a file outside the tree"
    assert (($options | values | get scope | uniq) == [user]) "link: a machine's option never reaches the user layer that writes it"
    let pending = restart-reason
    let restart = then-step restart-due "new QML type files, changed library scripts or renamed inline components"

    let decls = [
        # in place: quickshell's watcher follows the inode; a new type file, changed library script or renamed inline
        # component needs a restart, which only I start
        ($files | each {|f|
            let dest = $dir | path join $f.name
            let src = "config" | path join $f.name
            let new_type = (type-file $f.name) and not ($dest | path exists)
            let then = if $new_type or (library-js $src) or (components-changed $src $dest) { $restart } else { [] }
            file-copy $src $dest --in-place --then $then --mode (if ($f.mode | str substring 2..2) == "x" { "755" } else { "644" })
        })
        (step restart-due $pending --done=($pending == ""))
        (link-commands --prefix $COMMAND_PREFIX ...$COMMANDS)
        # not enabled: hyprland_autostart.lua starts it
        (unit-file services/quickshell.service)
        (unit-file services/quickshell-reminders-rearm.service --enable)
        ...(generated $cfg)
        # the settings window outside hyprland (settings-only.qml), listed in Plasma's launcher only
        (file-render config/dotfiles-settings.desktop (xdg data applications dotfiles-settings.desktop) {SHELL_CONFIG: (shell-path)})
    ]
    let targets = $decls | decls-flatten | get target
    assert (($targets | uniq | length) == ($targets | length)) $"link: one path written twice: ($targets | uniq --repeated | to nuon)"
    $decls
}

# Notes that the running shell needs a restart its hot reload cannot replace; never restarts the live shell itself.
# Once per run: the copies' --then and the pending step may both call it.
export def restart-due [reason: string]: nothing -> nothing {
    assert ($reason != "") "restart-due: a note without its reason"
    if (unit-started) == null { return }

    let mark = restart-mark
    let run = $env.DOT_RUN_ID? | default ""
    if $run != "" and ($mark | path exists) and (open --raw $mark | str trim) == $run { return }

    mkdir ($mark | path dirname)
    $run | save --force $mark
    assert ((open --raw $mark) == $run) $"restart-due: ($mark) does not hold this run, the note repeats"
    log-note $"quickshell: ($reason), the running shell keeps its old code until it restarts: SUPER+SHIFT+r or (shell-path restart.nu)"
}

export def apply [cfg: record] {
    let files = generated $cfg
    assert ($files | all { $in.then | is-empty }) "apply: a live option asks for a restart"
    $files
}
