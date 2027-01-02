#!/usr/bin/env -S nu --no-config-file
# Headless tiers side by side on scratch dirs, never the live session; a tier without its tools skips with a note.

use std/assert
use mod.nu [BAR_WIDGETS POMODORO_OPTIONS PREFS_OPTIONS options]
use test/qml-test.nu [qml-test-available qml-test-run session-run shell-offscreen-build]
use test/qml-cases.nu *
use test/toggles-world.nu [toggles-run]
use checks.nu [check checks-exit stubs-save]
use config/plugins/bar/widgets/audio-output.nu [outputs-from]
use config/plugins/bar/widgets/drives.nu [drives-from error-from]
use config/plugins/bar/widgets/obs-status.nu [layout-next]
use config/plugins/bar/widgets/system-stats.nu [sample-wh]
use config/plugins/bar/widgets/timezone-offsets.nu [ZONES_DEFAULT]
use ../../base/tlp/mod.nu [UPOWER_LEVELS]
use config/plugins/bar/widgets/homelab-status.nu [auth-headers minecraft-from query-all source-load]
use config/plugins/bar/widgets/weather.nu [
    alerts-current area-tokens-map base-current base-for base-ink base-plan place-current place-key radar-bbox radar-extent
    radar-plan-dwd reply-current windy-threshold
]

const HERE = path self .
const REPO = path self ../../..
const LIB = path self ../../../scripts/lib
const TREE = path self config
const HYPRLAND = path self ../hyprland
const WALLPAPERS = path self ../../../wallpapers
const THEMES = path self ../../../themes
const MEDIA_DRIVER = path self test/media-driver.py
const HYPRLAND_RENDER = path self test/hyprland-render.nu
const WEATHER = path self config/plugins/bar/widgets/weather.nu
const ART_ACCENT = path self config/scripts/art-accent.nu
const CAPTURE = path self config/scripts/capture.nu
const REMINDER = path self config/scripts/reminder.nu
const SCREENSHOT = path self ../hyprland/scripts/screenshot.nu
const TEST_TIME_MAX = 25sec
const MEDIA_WAIT_MAX = 60sec
# test/media-driver.py's scenario groups, run side by side
const MEDIA_GROUPS = [playback selection covers]
const WIDGETS_WAIT_MAX = 15sec
# a hang bound, not a budget: under lint's load on a laptop a clean render passes 30sec
const HYPRLAND_WAIT_MAX = 90sec

# A scenario that stops at its first broken step: one row, the step's message as what it got.
def attempt [case: string, body: closure]: nothing -> record {
    let got = try { do $body; null } catch {|e| $e.msg }
    check $case null $got
}

def missing [tools: list<string>]: nothing -> list<string> {
    assert ($tools | is-not-empty) "missing: no tool named, the tier would run without what it needs"
    $tools | where { which $in | is-empty }
}

def tier-skip [tier: string, reason: string]: nothing -> list<record> {
    print --stderr $"desktop.test: warn: skipped the ($tier) tier, ($reason)"
    []
}

const NOT_WIDGETS = [BarSection]
const UNBLURRED = [background notification-image-grab]
const QUOTE_KEYS = [text author cite source]
const QUOTE_CHARS_MAX = 300

def captures [text: string, pattern: string]: nothing -> list<string> {
    assert ($pattern =~ '\((?!\?)') $"captures: no plain group in ($pattern)"
    $text | parse --regex $pattern | get capture0 | uniq
}

def widget-names []: nothing -> list<string> {
    let stems = glob ($TREE | path join plugins bar widgets "*.qml") | each { path parse | get stem }
    for name in $NOT_WIDGETS { assert ($name in $stems) $"widget-names: ($name) is excluded and gone" }
    $stems | where $it not-in $NOT_WIDGETS | sort
}

def blur-missing []: nothing -> list<string> {
    let rules = open --raw ($HYPRLAND | path join config hyprland_windowrules.lua)
    let namespace = $rules | parse --regex 'name = "quickshell-blur",\s*match = \{\s*namespace = (?<lua>"[^,]+"),' | get 0.lua
    let pattern = $namespace | parse --regex '"(?<part>[^"]+)"' | get part | str join
    assert ($pattern starts-with "^") $"blur-missing: the rule takes any prefix: ($pattern)"
    assert ($pattern ends-with "$") $"blur-missing: the rule takes any suffix: ($pattern)"

    let qml = glob ($TREE | path join "**/*.qml")
    let cards = $qml | each { open --raw $in | parse --regex '(?m)^\s*name: "(?<n>[a-z-]+)"' | get n } | flatten
    let layers = $qml | each { open --raw $in | parse --regex 'WlrLayershell\.namespace: "quickshell-(?<n>[a-z-]+)"' | get n } | flatten
    assert ($cards | is-not-empty) "blur-missing: no named card found in the QML"
    assert ($layers | is-not-empty) "blur-missing: no layer namespace found in the QML"

    $cards ++ $layers | uniq | where $it not-in $UNBLURRED and $it != "panel-" | where {|n| not ($"quickshell-($n)" =~ $pattern) }
}

def executable-problems [files: list<path>, what: string]: nothing -> list<string> {
    assert ($files | is-not-empty) $"executable-problems: the keybindings name no ($what)"
    $files | each {|f|
        if not ($f | path exists) { $"($what) ($f) does not exist" } else if (^test -x $f | complete).exit_code != 0 {
            $"($what) ($f) is not executable"
        }
    } | compact
}

# quickshell's QML: target name to the text of the files declaring that IpcHandler.
def ipc-handlers []: nothing -> record {
    let handlers = glob $"($TREE)/**/*.qml" | each {|file|
        let text = open --raw $file
        # a plain `target: "x"`, or Bar.qml's per-screen `ownsGlobalIpcTarget ? "bar" : ...`
        let targets = (captures $text 'target:\s*"([^"]+)"') ++ (captures $text 'ipcTarget:[^\n]*\?\s*"([^"]+)"')
        $targets | each {|target| {target: $target, text: $text} }
    } | flatten | reduce --fold {} {|it, acc| $acc | upsert $it.target (($acc | get --optional $it.target | default "") + $it.text) }
    assert ("bar" in $handlers) $"ipc-handlers: the bar's per-screen target is not among ($handlers | columns | to nuon)"
    $handlers
}

# Every target a bind in hyprland_keybindings.lua names: a renamed script or IPC function leaves a key that does nothing.
def keybinding-checks []: nothing -> list<record> {
    let lua = open --raw ($HYPRLAND | path join config hyprland_keybindings.lua)
    let scripts = captures $lua 'hypr_script\("([^"]+)"\)' | each { $HYPRLAND | path join scripts $in }
    let dotfiles = captures $lua '\$DOTFILES/([^ "'']+)' | where not ($it | str ends-with "/") | each { $REPO | path join $in }

    # scripts/mod.nu and the modules link <name>.nu or <name>.sh as ~/.local/bin/<name>; quickshell's as qs-<name>
    let sources = glob $"($REPO)/{scripts,configs}/**/*.{nu,sh}" --exclude [**/secrets/**] | path parse | get stem | uniq
    let shell_sources = glob $"($TREE)/scripts/*.{nu,sh}" | path parse | get stem
    let commands = captures $lua 'shell_bin\("([^"]+)"\)'
    assert ($commands | any { $in starts-with "qs-" }) $"keybinding-checks: no qs- command among ($commands | to nuon)"
    let bins = $commands | where {|name|
        not (if ($name | str starts-with "qs-") { ($name | str substring 3..) in $shell_sources } else { $name in $sources })
    }

    let handlers = ipc-handlers
    let calls = (
        ($lua | parse --regex 'quickshell_call\("([^"]+)",\s*"([A-Za-z]+)' | rename target function)
        ++ ($lua | parse --regex 'quickshell_toggle\("([^"]+)"\)' | rename target | insert function toggle)
        ++ ($lua | parse --regex 'quickshell_cmd\("([^"]+)",\s*"([A-Za-z]+)"' | rename target function)
    )

    let broken_calls = $calls | each {|call|
        let text = $handlers | get --optional $call.target
        if $text == null { $"($call.target): no IpcHandler" } else if not ($text =~ $"function ($call.function)\\\(") {
            $"($call.target).($call.function): no such function"
        }
    } | compact

    let qml = glob $"($TREE)/**/*.qml" | each { open --raw $in } | str join "\n"
    let panels = captures $lua 'panel = "([^"]+)"'
    let plugins = open --raw ($TREE | path join plugins Plugins.js)
    let summoned = captures $lua 'summon ([a-z.]+) '
    assert ($summoned | is-not-empty) "keybinding-checks: no summoned plugin parsed"
    let executables = (executable-problems $scripts hypr_script) ++ (executable-problems $dotfiles "$DOTFILES script")

    [
        (check "keybinds: hypr_script and $DOTFILES scripts exist, executable" [] $executables)
        (check "keybinds: every shell_bin has its source" [] $bins)
        (check "keybinds: quickshell calls parsed" true ($calls | is-not-empty))
        (check "keybinds: every quickshell call has its target and function" [] $broken_calls)
        (check "keybinds: bar panels parsed" true ($panels | is-not-empty))
        (check "keybinds: every bar panel has its widget" [] ($panels | where {|p| not ($qml =~ $"moduleName:\\s*\"($p)\"") }))
        (check "keybinds: every summoned plugin is in Plugins.js" [] ($summoned | where {|id| not ($plugins =~ $"\"($id)\"") }))
    ]
}

def quote-problems [file: string, quote: record]: nothing -> list<string> {
    let text = $quote.text? | default ""
    [
        (if not ($WALLPAPERS | path join $file | path exists) { "no such wallpaper" })
        (if ($quote | columns | any { $in not-in $QUOTE_KEYS }) { $"keys other than ($QUOTE_KEYS | str join ', ')" })
        (if ($text | str length --grapheme-clusters) not-in 1..$QUOTE_CHARS_MAX {
            $"text not within 1..($QUOTE_CHARS_MAX) characters"
        })
        (if ($quote.author? | default "" | is-empty) { "no author" })
        (if ($quote.source? | default "") !~ '^https://' { "source is not an https URL" })
    ] | compact | each { $"($file): ($in)" }
}

# A flat `name: ({ key: value, ... })` object literal in a QML file, each value one JSON scalar.
def qml-object-read [file: path, name: string]: nothing -> record {
    let literals = open $file | parse --regex ('(?s)\b' + $name + ': \(\{(?<body>.*?)\}\)') | get body
    assert equal ($literals | length) 1 $"qml-object-read: ($name) literals in ($file)"
    let entries = $literals.0 | lines | where not ($it | str trim | str starts-with "//") | str join " " | split row ","
        | where ($it | str trim | is-not-empty)
    let pairs = $entries | parse --regex '^\s*(?<key>\w+):\s*(?<value>.+?)\s*$'
    assert equal ($pairs | length) ($entries | length) $"qml-object-read: an entry of ($name) is no key and value"
    assert ($pairs | is-not-empty) $"qml-object-read: ($name) in ($file) is empty"
    $pairs | reduce --fold {} {|row, out| $out | insert $row.key ($row.value | from json) }
}

# The defaults of the options behind `keys`, keyed like `keys`.
def option-defaults [keys: record]: nothing -> record {
    for option in ($keys | values) { assert ($option in $options) $"option-defaults: mod.nu has no option ($option)" }
    $keys | update cells {|option| $options | get $option | get default }
}

# The fallbacks a missing generated json leaves are hand copies of the option defaults in mod.nu.
# Util.qml's battery low and critical percents
def battery-levels []: nothing -> record {
    let util = open --raw ($TREE | path join Commons/Util.qml)
    let level = {|name| $util | parse --regex ('property int battery' + $name + 'Percent: (?<value>\d+)') | get 0.value | into int }
    let levels = {low: (do $level Low), critical: (do $level Critical)}
    assert ($levels.critical > 0) $"battery-levels: critical at ($levels.critical) percent never shows"
    assert ($levels.low > $levels.critical) $"battery-levels: low never shows before critical: ($levels | to nuon)"
    $levels
}

# Theme.qml's fx knobs that are options (quickshell's theme-config), keyed by the knob, their fallback each
const THEME_FX_OPTIONS = {glowStrength: fx_glow, scanlineOpacity: fx_scanlines, matrixRain: fx_matrix_rain}

def theme-fx-fallbacks []: nothing -> record {
    let knobs = open --raw ($TREE | path join Commons/Theme.qml) | parse --regex '"(?<key>\w+)": \["fx", (?<value>[-0-9.]+)'
        | where key in $THEME_FX_OPTIONS
    assert equal ($knobs.key | sort) ($THEME_FX_OPTIONS | columns | sort) "theme-fx-fallbacks: Theme.qml's fx knobs"
    $knobs | reduce --fold {} {|row, out| $out | insert $row.key ($row.value | into float) }
}

def fallback-default-checks []: nothing -> list<record> {
    let prefs = qml-object-read ($TREE | path join Commons/Prefs.qml) defaults
    let pomodoro = qml-object-read ($TREE | path join Commons/TimerState.qml) pomoConfigDefault
    let unknown = $prefs | columns | where $it not-in $PREFS_OPTIONS
    assert ($unknown | is-empty) $"fallback-default-checks: Prefs.qml's ($unknown | to nuon) have no option"
    # a string property holds no null: an unset path is "" there
    let prefs_want = option-defaults ($PREFS_OPTIONS | select ...($prefs | columns)) | update cells { default "" }
    let theme_fx_want = option-defaults $THEME_FX_OPTIONS | update cells { into float }
    [
        (check "Prefs.qml's defaults are the options' defaults" $prefs_want $prefs)
        (check "TimerState.qml's pomoConfigDefault is the pomodoro defaults" (option-defaults $POMODORO_OPTIONS) $pomodoro)
        (check "timezone-offsets.nu's ZONES_DEFAULT is clock_zones' default" $options.clock_zones.default $ZONES_DEFAULT)
        (check "Util.qml's battery levels are base/tlp's UPOWER_LEVELS" ($UPOWER_LEVELS | select low critical) (battery-levels))
        (check "Theme.qml's fx fallbacks are the fx options' defaults" $theme_fx_want (theme-fx-fallbacks))
    ]
}

# A toggle of more states than off and on is a choice in the settings window, which runs its `set <state>`.
def toggle-set-missing []: nothing -> list<string> {
    let choices = glob ($REPO | path join scripts toggles toggle-*.nu) | where { open --raw $in | str contains "--states" }
    assert ($choices | is-not-empty) "toggle-set-missing: no toggle declares --states, the marker was renamed"
    $choices | where { (open --raw $in) !~ 'def (--wrapped )?"main set"' } | each { path basename } | sort
}

def static-checks []: nothing -> list<record> {
    let quoted = open ($WALLPAPERS | path join quotes.json)
    assert ($quoted | is-not-empty) "static-checks: quotes.json holds no quote"
    let quotes = $quoted | items {|file, quote| quote-problems $file $quote } | flatten
    [
        (check "BAR_WIDGETS names exactly the bar widgets" (widget-names) ($BAR_WIDGETS | sort))
        (check "every translucent surface is in the quickshell-blur rule" [] (blur-missing))
        (check "every wallpaper quote is whole" [] $quotes)
        (check "every multi-state toggle takes set <state>" [] (toggle-set-missing))
    ] ++ (keybinding-checks) ++ (fallback-default-checks)
}

const QML_SOURCES = [
    plugins/clipboard/ClipboardHistory.js plugins/image-picker/ImagePickerModel.js
    plugins/notifications/NotificationLogic.js services/AppSearch.js plugins/settings/Schema.js Ui/ConfirmArm.qml
]
const SCHEMA_CASES = [
    [type nu value want];
    [string string "de" '"de"']
    [string string "ctrl:nocaps,terminate:ctrl_alt_bksp" '"ctrl:nocaps,terminate:ctrl_alt_bksp"']
    [path string "/dev/dri/by-path/pci-0000:03:00.0-render" '"/dev/dri/by-path/pci-0000:03:00.0-render"']
    [string string "" '""']
    [string string "true" '"true"']
    [string string "1.0" '"1.0"']
    [string string "null" '"null"']
    [string string null "null"]
    [float float -0.5 "-0.5"]
    [int int -5 "-5"]
    [int int 95 "95"]
    [bool bool false "false"]
    [list "list<string>" ["10.100.0.*" "a b"] '["10.100.0.*", "a b"]']
    [list "list<int>" [9003 9004] "[9003, 9004]"]
    [json record {"1": "DP-2"} '{"1": "DP-2"}']
    [filesize filesize 2147483648 "2147483648b"]
    [filesize "filesize?" null "null"]
    [multi "list<string>" ["base" "programming/docker"] '["base", "programming/docker"]']
]
# a copy of scripts/lib/dot-cli.nu's `main set` parse: a change there is mirrored here by hand
const READER = '
def main [] {}
def "main set" [target?: string, ...value: any, --default, --machine, --json, --no-system] {
    let value = $value | get --optional 0
    let parsed = if ($value | describe) != "string" { $value } else {
        try { $value | from nuon } catch { try { $value | from json } catch { $value } }
    }
    print ($parsed | to nuon)
}'

def qml-units [root: path]: nothing -> list<record> {
    let tests = {
        util: $UTIL_TEST, clipboard: $CLIPBOARD_TEST, image_picker: $IMAGE_PICKER_TEST, notifications: $NOTIFICATIONS_TEST
        appsearch: $APPSEARCH_TEST, schema: $SCHEMA_TEST, confirm_arm: $CONFIRM_ARM_TEST
    }

    let run = qml-test-run $tests {|dir|
        $QML_SOURCES | each {|f| cp ($TREE | path join $f) $dir }
        $".pragma library\nvar CASES = ($SCHEMA_CASES | select type value | to json --raw)\n" | save ($dir | path join SchemaCases.js)

        # Util alone in a module, so the service singletons it would pull in stay unloaded
        let module = $dir | path join utiltest
        mkdir $module

        open --raw ($TREE | path join Commons Util.qml) | str replace --all --regex '(?m)^import Quickshell.*\n' ''
        | save ($module | path join Util.qml)
        "module utiltest\nsingleton Util 1.0 Util.qml\n" | save ($module | path join qmldir)
        cp ($TREE | path join Commons Palette.js) $module
        let themes = glob ($THEMES | path join "*.json") | sort | each {|f| {name: ($f | path parse | get stem), spec: (open $f)} }
        assert ($themes | is-not-empty) $"qml-units: no palette in ($THEMES), Util's contrast is checked on none"
        $".pragma library\nvar THEMES = ($themes | to json --raw);\n" | save ($module | path join Themes.js)
    }

    let failed = $run.output | lines | where $it =~ '^(FAIL!|\s+(Actual|Expected|Loc)\b)' | str trim
    let term = $run.output | lines | parse --regex 'qml: TERM (?<script>.*)$' | get --optional 0.script | default ""
    if $term != "" {
        assert ($term | str contains "'dot'") $"qml-units: no 'dot' to swap for echo, it would run: ($term)"
        assert ($term | str contains "; echo; read") $"qml-units: no read to drop, it would wait for a key: ($term)"
    }
    # the terminal command with dot swapped for echo and its read dropped: what the shell would run
    let echoed = ^bash -c ($term | str replace "; echo; read" "; exit 0; read" | str replace "'dot'" "'echo'") | str trim

    let args = $run.output | lines | parse --regex 'qml: ARG (?<arg>.*)$' | get arg | each { from json }
    let reader = $root | path join reader.nu
    $READER | save $reader

    let stored = $SCHEMA_CASES | zip $args | each {|pair|
        let got = ^nu --no-config-file $reader set -- x.y $pair.1 | str trim
        let want = $pair.0.want | from nuon | to nuon
        if $got != $want { $"($pair.0.type) ($pair.0.value | to nuon): argument ($pair.1) stored as ($got), want ($want)" }
    } | compact

    [
        (check "qml: every TestCase passes" {exit: 0, failed: []} {exit: $run.exit_code, failed: $failed})
        (check "schema: the terminal command quotes its argument" "it's" $echoed)
        (check "schema: an argument per case" ($SCHEMA_CASES | length) ($args | length))
        (check "schema: every argument reads back as its value" [] $stored)
    ]
}

const GIB = 1073741824
const DRIVE_NODE = {
    rm: false, hotplug: false, label: null, fstype: null, mountpoints: [null], fsused: null, fssize: null, model: null,
    vendor: null, tran: null, ro: false
}

def node [name: string, type: string, fields: record = {}]: nothing -> record {
    let whole = $DRIVE_NODE | merge {name: $name, path: $"/dev/($name)", type: $type, size: $GIB}
    let unknown = $fields | columns | where $it not-in ($whole | columns | append children)
    assert ($unknown | is-empty) $"node: lsblk answers no ($unknown | to nuon)"
    assert ($type in [disk part crypt rom]) $"node: lsblk names no type ($type)"
    $whole | merge $fields
}

def volume [name: string, fstype: string, fields: record = {}]: nothing -> record {
    let whole = {
        path: $"/dev/($name)", name: $name, label: "", fstype: $fstype, sizeBytes: $GIB, mountpoint: "", usedBytes: null,
        fsSizeBytes: null, locked: false, readOnly: false
    }
    let unknown = $fields | columns | where $it not-in ($whole | columns)
    assert ($unknown | is-empty) $"volume: drives.nu gives a volume no ($unknown | to nuon)"
    $whole | merge $fields
}

# a laptop's one card, its speakers and the HDMI ports beside them: what the output list adds to the sinks
def audio-output-checks []: nothing -> list<record> {
    let profile = {|sinks, priority, available| {description: "", sinks: $sinks, sources: 0, priority: $priority, available: $available} }
    let port = {|type, availability, profiles, properties|
        {description: $type, type: $type, availability: $availability, properties: $properties, profiles: $profiles}
    }
    let speakers = "output:analog-stereo+input:analog-stereo"
    let tv = "output:hdmi-stereo+input:analog-stereo"

    let laptop = {
        name: pch, active_profile: $speakers
        profiles: {
            off: (do $profile 0 0 true)
            $speakers: (do $profile 1 6565 true)
            "output:hdmi-stereo": (do $profile 1 5900 true)
            $tv: (do $profile 1 5965 true)
            "output:hdmi-surround": (do $profile 1 800 true)
            "output:hdmi-stereo-extra1": (do $profile 1 5700 false)
            pro-audio: (do $profile 4 1 true)
        }
        ports: {
            speaker: (do $port Speaker "availability unknown" [$speakers] {})
            headphones: (do $port Headphones "not available" [$speakers] {})
            hdmi-0: (do $port HDMI available ["output:hdmi-stereo" $tv "output:hdmi-surround"] {"device.product.name": "LG TV"})
            hdmi-1: (do $port HDMI "not available" ["output:hdmi-stereo-extra1"] {})
            spdif: (do $port SPDIF "availability unknown" ["output:hdmi-stereo"] {})
        }
    }

    assert ($laptop.active_profile in $laptop.profiles) "audio-output-checks: the laptop plays a profile it has not"
    assert ($laptop.ports | values | get profiles | flatten | all { $in in $laptop.profiles }) "audio-output-checks: a port of no profile"

    [
        (check "audio: a plugged TV is offered, with the microphone kept" [{card: pch, profile: $tv, label: "LG TV"}] (outputs-from [$laptop]))
        (check "audio: the speakers are offered while the TV plays" [{card: pch, profile: $speakers, label: Speaker}] (
            outputs-from [($laptop | merge {active_profile: $tv})]
        ))
        (check "audio: a card turned off offers nothing" [] (outputs-from [($laptop | merge {active_profile: off})]))
    ]
}

# removable or hot-pluggable drives with media and their filesystems (mounted, open LUKS, locked), udisksctl's reasons
def drive-checks []: nothing -> list<record> {
    let internal = node nvme0n1 disk {tran: nvme, children: [(node nvme0n1p1 part {fstype: vfat, mountpoints: ["/boot"]})]}

    let stick = node sda disk {
        rm: true, vendor: "SanDisk ", model: "Cruzer", tran: usb
        children: [
            (node sda1 part {fstype: vfat, label: STICK, mountpoints: ["/run/media/u/STICK"], fsused: 100, fssize: 900})
            (node sda2 part {fstype: crypto_LUKS})
        ]
    }

    let ssd = node sdb disk {
        hotplug: true, tran: usb
        children: [(node sdb1 part {fstype: crypto_LUKS, children: [(node luks-x crypt {fstype: ext4, path: "/dev/mapper/luks-x"})]})]
    }

    let drives = [
        [name devices want];
        [none [$internal] []]
        [stick [$internal $stick] [{
            path: /dev/sda, name: "SanDisk Cruzer", sizeBytes: $GIB, transport: usb, canPowerOff: true
            volumes: [
                (volume sda1 vfat {label: STICK, mountpoint: "/run/media/u/STICK", usedBytes: 100, fsSizeBytes: 900})
                (volume sda2 crypto_LUKS {locked: true})
            ]
        }]]
        [open-luks [$ssd] [{
            path: /dev/sdb, name: sdb, sizeBytes: $GIB, transport: usb, canPowerOff: true
            volumes: [(volume luks-x ext4 {path: "/dev/mapper/luks-x"})]
        }]]
        [unpartitioned [(node sdc disk {rm: true, fstype: exfat})] [{
            path: /dev/sdc, name: sdc, sizeBytes: $GIB, transport: "", canPowerOff: true, volumes: [(volume sdc exfat)]
        }]]
        [no-media [(node sdd disk {rm: true, size: 0})] []]
        [optical [(node sr0 rom {rm: true, fstype: iso9660, ro: true})] [{
            path: /dev/sr0, name: sr0, sizeBytes: $GIB, transport: "", canPowerOff: false
            volumes: [(volume sr0 iso9660 {readOnly: true})]
        }]]
    ]

    let errors = [
        [stderr want];
        [
            "Error unmounting /dev/sdb1: GDBus.Error:org.freedesktop.UDisks2.Error.DeviceBusy: Error unmounting /dev/sdb1: target is busy\n"
            "target is busy"
        ]
        [
            "Error mounting /dev/sda1: GDBus.Error:org.freedesktop.UDisks2.Error.NotAuthorizedDismissed: Not authorized to perform operation"
            "Not authorized to perform operation"
        ]
        ["Object /dev/sdz not found" "Object /dev/sdz not found"]
    ]

    let drive_rows = $drives | each {|c| check $"drives: ($c.name)" $c.want (drives-from {blockdevices: $c.devices}) }
    $drive_rows ++ ($errors | each {|c| check $"drives: error-from ($c.stderr | str trim)" $c.want (error-from $c.stderr) })
}

const LAB_ROUTE = {path: "/", zone: internal, protocol: http, app: null, health: "/", onion: null, clearnet: true}
const LAB = {
    schema: 1
    domain: lab.test
    router: "192.0.2.1"
    zones: {internal: {subnet: "10.9.0.0/24", router: "10.9.0.1", ingress: 7}}
    guests: {
        "7": {name: "7-internal-core", zone: internal, ip: "10.9.0.7", powered: true, idle: null, roles: [collector dashboard nas]}
        "8": {name: "8-internal-nas", zone: internal, ip: "10.9.0.8", powered: true, idle: null, roles: []}
    }
    routes: {}
    infra: []
    proxmox: {ip: "192.0.2.2", url: "https://proxmox.lab.test"}
    monitoring: {prometheus: "http://10.9.0.7:9090", loki: "", grafana: "https://grafana.lab.test", dashboard: "/d/x", accessLog: ""}
}
const MC_EMPTY = {phase: [], players: [], dimensionTps: [], tickMean: [], memUsed: [], memLimit: [], metricsUp: [], startFailures: []}

def series [rows: list<list<any>>]: nothing -> list<record> {
    let servers = $rows | each { first }
    assert equal ($servers | uniq) $servers "series: a server is sampled once"
    $rows | each {|r| {metric: {server: $r.0}, value: ($r.1 | into float)} }
}

def phases [current: record]: nothing -> list<record> {
    let unknown = $current | values | where $it not-in [running sleeping starting]
    assert ($unknown | is-empty) $"phases: the exporter knows no ($unknown | to nuon)"
    $current | items {|server, phase|
        [running sleeping] | append $phase | uniq | each {|p| {metric: {server: $server, phase: $p}, value: (if $p == $phase { 1.0 } else { 0.0 })} }
    } | flatten
}

# the nas and dashboard links by lab-wide role (route, else the holder's url, else none), minecraft rows per server
def homelab-checks [root: path]: nothing -> list<record> {
    let routes = {
        homepage: ($LAB_ROUTE | merge {host: home.lab.test, vmid: 7, port: 8086})
        nas: ($LAB_ROUTE | merge {host: nas.lab.test, vmid: 7, port: 8085})
        files: ($LAB_ROUTE | merge {host: files.lab.test, vmid: 8, port: 8080})
    }
    let homeless = $routes | values | where ($it.vmid | into string) not-in $LAB.guests
    assert ($homeless | is-empty) $"homelab-checks: routes to no guest: ($homeless | to nuon)"

    let sources = [
        [name routes guests want];
        [routes-of-holder $routes $LAB.guests ["https://home.lab.test" "https://nas.lab.test" "10.9.0.7"]]
        [holder-url-without-route ($routes | reject homepage) $LAB.guests ["https://grafana.lab.test/d/x" "https://nas.lab.test" "10.9.0.7"]]
        [no-holder $routes ($LAB.guests | update "7".roles []) ["" "" ""]]
    ] | each {|c|
        let src = source-load ($LAB | update routes $c.routes | update guests $c.guests)
        check $"homelab: ($c.name)" $c.want [$src.links.homepage $src.links.nas $src.nas_ip]
    }

    # a route marked page: false (a feed or api) is no guest link; one without the field still is
    let feed = $routes | insert cal ($LAB_ROUTE | merge {host: cal.lab.test, vmid: 8, port: 5232, page: false})
    let pages = [
        [name routes want];
        [feed-beside-page $feed "https://files.lab.test"]
        [feed-only ($feed | reject files) ""]
    ] | each {|c|
        let src = source-load ($LAB | update routes $c.routes)
        check $"homelab: ($c.name)" $c.want ($src.by_ip | get "10.9.0.8" | get url)
    }

    let sources = $sources ++ $pages

    # a demand guest (an idle window) asleep is no outage
    let demand = $LAB.guests | upsert "9" {name: "9-internal-media", zone: internal, ip: "10.9.0.9", powered: true, idle: "30m", roles: []}
    let by_ip = (source-load ($LAB | update guests $demand)).by_ip

    let running = {
        phase: (phases {atm: running, vanilla: sleeping})
        players: (series [[atm 3] [vanilla 0]])
        dimensionTps: (series [[atm 19.87]])
        tickMean: (series [[atm 30]])
        memUsed: (series [[atm (6 * $GIB)]])
        memLimit: (series [[atm (12 * $GIB)]])
        metricsUp: (series [[atm 1]])
        startFailures: (series [[atm 0] [vanilla 0]])
    }

    let atm = {name: atm, phase: running, players: 3, tps: 19.9, memUsedBytes: (6.0 * $GIB), memLimitBytes: (12.0 * $GIB), startFailures: 0}
    let asleep = {|name| {name: $name, phase: sleeping, players: 0, tps: null, memUsedBytes: null, memLimitBytes: null, startFailures: 0} }

    let minecraft = [
        [name series want];
        [empty $MC_EMPTY []]
        [all-sleeping ($MC_EMPTY | merge {phase: (phases {vanilla: sleeping, atm: sleeping})}) [(do $asleep atm) (do $asleep vanilla)]]
        [running-first $running [$atm (do $asleep vanilla)]]
        [tick-without-dimensions ($running | merge {
            phase: (phases {vanilla: running}), dimensionTps: [], tickMean: (series [[vanilla 62.5]]), metricsUp: (series [[vanilla 1]])
        })
            [{name: vanilla, phase: running, players: 0, tps: 16.0, memUsedBytes: null, memLimitBytes: null, startFailures: 0}]]
        [tick-capped ($running | merge {dimensionTps: [], tickMean: (series [[atm 12]])}) [($atm | update tps 20) (do $asleep vanilla)]]
        [metrics-down ($running | merge {metricsUp: (series [[atm 0]])})
            [($atm | merge {tps: null, memUsedBytes: null, memLimitBytes: null}) (do $asleep vanilla)]]
        [start-failure ($MC_EMPTY | merge {phase: (phases {smeadcraft: starting}), startFailures: (series [[smeadcraft 0.4]])})
            [((do $asleep smeadcraft) | merge {phase: starting, startFailures: 1})]]
        [no-current-phase ($MC_EMPTY | merge {phase: [{metric: {server: atm, phase: running}, value: 0.0}]})
            [((do $asleep atm) | update phase unknown)]]
    ] | each {|c| check $"minecraft: ($c.name)" $c.want (minecraft-from $c.series) }

    # port 1 refuses: a query that fails must not read as "no alerts"
    let unanswered = try { query-all "http://127.0.0.1:1" {firing: homelab_alert_firing}; "answered" } catch { "failed" }
    let refused = check "homelab: a failed query fails the sample" failed $unanswered

    # the lab's read login (core/alloy's host:password copy): basic auth once it exists, no header before
    let login = $root | path join read-login
    assert (not ($login | path exists)) $"homelab-checks: ($login) is there before the check without one"
    let https = "https://prometheus.lab.test"
    let unauthed = auth-headers $login $https
    "pc:pass:word\n" | save $login
    let auth = [
        (check "homelab: no read login, no auth header" {} $unauthed)
        (check "homelab: read login as basic auth over https" {Authorization: $"Basic ("pc:pass:word" | encode base64)"} (auth-headers $login $https))
        (check "homelab: no read login over plain http" {} (auth-headers $login "http://10.9.0.100:9090"))
    ]

    let on_demand = ["10.9.0.7" "10.9.0.9"] | each {|ip| $by_ip | get $ip | get onDemand }
    let idle = check "homelab: onDemand of an always-on and an idle-window guest" [false true] $on_demand
    $sources ++ $auth ++ [$refused $idle] ++ $minecraft
}

const NOW = 1_800_000_000
const BERLIN = {lat: 52.52, lon: 13.40}
const BERLIN_COORDS = "52.52,13.40"
const VIENNA = {lat: 48.20, lon: 16.37}
const LISBON = {lat: 38.72, lon: -9.14}

def query [url: string]: nothing -> record {
    let params = $url | url parse | get params
    assert ($params | is-not-empty) $"query: ($url) asks for nothing"
    assert equal ($params.key | uniq) $params.key $"query: a key twice in ($url)"
    $params | transpose -dr
}

def reply [alerts: list]: nothing -> record {
    let endless = $alerts | where { "endsAt" not-in $in }
    assert ($endless | is-empty) $"reply: weather.nu always gives an endsAt, null included: ($endless | to nuon)"
    {ok: true, supported: true, alerts: $alerts}
}

# alerts in unix seconds, caches keyed by place, the base map aligned with the radar, two offline cache hits
def weather-checks [root: path]: nothing -> list<record> {
    let alerts = [
        [name alerts want];
        [running [{event: a, startsAt: null, endsAt: ($NOW + 60)}] [a]]
        [open-ended [{event: a, startsAt: null, endsAt: null}] [a]]
        [ended-since [{event: a, startsAt: null, endsAt: $NOW} {event: b, startsAt: null, endsAt: ($NOW + 1)}] [b]]
        [none [] []]
    ] | each {|c| check $"weather alerts: ($c.name)" $c.want (reply $c.alerts | alerts-current $NOW | get alerts | get -o event) }

    let berlin = place-key $BERLIN.lat $BERLIN.lon
    let place = {address: {country_code: de}, key: $berlin}
    let cached = reply [] | insert key $berlin

    # every text keeps its own tokens, a missing address key ("") included wherever it sorts
    let tokens = [["Kreis Ansbach" Bayern ""] ["Kreis Ansbach" "" Bayern] [""] []] | each {|texts|
        let map = area-tokens-map $texts
        let named = {|text, tokens| if $text in $texts { $tokens } }
        let want = {empty: [], bayern: (do $named Bayern [bayern]), kreis: (do $named "Kreis Ansbach" [ansbach])}
        check $"weather: area tokens of ($texts | to nuon)" $want {
            empty: ($map | get -o "")
            bayern: (if "Bayern" in $texts { $map | get -o Bayern })
            kreis: (if "Kreis Ansbach" in $texts { $map | get -o "Kreis Ansbach" })
        }
    }

    let half = 512 * 156543.03392 / 128 / 2 | into string --decimals 6
    let plan = base-plan $BERLIN.lat $BERLIN.lon
    let frame = query (radar-plan-dwd $BERLIN.lat $BERLIN.lon | first | get url)
    let lisbon = base-plan $LISBON.lat $LISBON.lon
    let vienna = place-key $VIENNA.lat $VIENNA.lon
    assert ($vienna != $berlin) "weather-checks: Vienna shares Berlin's cell, no miss to check"
    assert ($lisbon.extent != $plan.extent) "weather-checks: Lisbon shares Berlin's extent, no other base to refuse"
    let aligned = [relief lines] | each {|part| query ($plan | get $part) | select bbox srs width height } | uniq

    $alerts ++ $tokens ++ [
        (check "weather: windy threshold per unit" [39.0 24.2 39.0] (["km/h" "mp/h" null] | each { windy-threshold $in }))
        (check "weather: same cell served" $place ($place | place-current (place-key 52.51 13.41)))
        (check "weather: other cell, keyless, no place: a miss" [null null null] [
            ($place | place-current $vienna) ({address: {country_code: de}} | place-current $berlin) (null | place-current $berlin)
        ])
        (check "weather: place key is a hash" true ($berlin =~ '^[0-9a-f]{64}$'))
        (check "weather: same place reply served" $cached ($cached | reply-current $berlin))
        (check "weather: other place, keyless, no reply: a miss" [null null null] [
            ($cached | reply-current $vienna) (reply [] | reply-current $berlin) (null | reply-current $berlin)
        ])
        (check "weather: bbox at null island" $"-($half),-($half),($half),($half)" (radar-bbox 0.0 0.0))
        (check "weather: base layers share the radar frame" [($frame | select bbox srs width height)] $aligned)
        (check "weather: base transparency" ["false" "true"] [(query $plan.relief).transparent (query $plan.lines).transparent])
        (check "weather: bundeslaender in dwd range" "dwd:Warngebiete_Bundeslaender,dwd:Laender" (query $plan.lines).layers)
        (check "weather: extent key per place" [true false] [
            ($plan.extent == (radar-extent $BERLIN.lat $BERLIN.lon)) ($plan.extent == (radar-extent 52.53 13.40))
        ])
        (check "weather: attribution in dwd range" true ("GeoBasis-DE / BKG" in $plan.attribution))
        (check "weather: no bundeslaender outside dwd range" ["dwd:Laender" false] [
            (query $lisbon.lines).layers ("GeoBasis-DE / BKG" in $lisbon.attribution)
        ])
        (attempt "weather: base ink and cache" {|| weather-base ($root | path join base) $plan $lisbon })
        (attempt "weather: alerts cache hit end to end" {|| weather-alerts-cached ($root | path join alerts) $berlin })
    ]
}

# the white ink (water and lines at level, lowland near none, slopes above) and the base cache per extent and recipe
def weather-base [dir: path, plan: record, lisbon: record]: nothing -> nothing {
    mkdir $dir
    let relief = $dir | path join relief.png
    let lines = $dir | path join lines.png
    let mask = $dir | path join mask.png

    ^magick -size 40x40 xc:"rgb(60,140,220)" xc:"rgb(175,200,164)" xc:"rgb(100,110,90)" xc:"rgb(175,200,164)" +append $relief
    ^magick -size 120x40 xc:none -size 40x40 xc:black +append $lines

    assert (base-ink $relief $lines $mask) "ink failed"

    let alpha = [20 60 100 140] | each {|x| ^magick $mask -format $"%[fx:p{($x),20}.a]" info: | into float }
    let colour = ^magick $mask -format "%[channels] %[fx:minima.r]" info:

    assert (($alpha.0 - 0.3 | math abs) <= 0.02) $"water inked at ($alpha.0)"
    assert ($alpha.1 <= 0.1) $"lowland inked at ($alpha.1)"
    assert ($alpha.2 > $alpha.1) $"a slope inked no more than the lowland: ($alpha | to nuon)"
    assert (($alpha.3 - 0.7 | math abs) <= 0.02) $"lines inked at ($alpha.3)"

    assert ($colour starts-with "graya") $"the mask has channels ($colour)"
    assert ($colour ends-with " 1") $"ink is not white: ($colour)"

    let file = $dir | path join base.png
    ^magick -size 1x1 xc:white $file
    let base = {ok: true, file: $file, extent: $plan.extent, recipe: $plan.recipe, attribution: $plan.attribution}

    assert (($base | base-current $plan) == $base) "same extent base missed"
    assert (($base | base-current $lisbon) == null) "other extent base served"
    assert (($base | upsert recipe x | base-current $plan) == null) "other recipe base served"
    assert (($base | upsert file ($dir | path join gone.png) | base-current $plan) == null) "base without mask served"
    assert (($base | upsert ok false | base-current $plan) == null) "a failed base served"
    assert ((null | base-current $plan) == null) "no base served"

    mkdir ($dir | path join quickshell radar)
    let manifest = $dir | path join quickshell radar base.json
    $base | to json -r | save $manifest
    ^touch -d "-400 days" $manifest
    let before = ls -l $manifest | get 0.modified

    let got = with-env {XDG_CACHE_HOME: $dir} { base-for $BERLIN.lat $BERLIN.lon }
    assert ($got == $base) $"base cache hit: ($got | to nuon)"
    assert ((ls -l $manifest | get 0.modified) == $before) "a cache hit wrote the manifest again"
}

# a cache hit for the pinned place needs no network, its times pass through however old the cache is
def weather-alerts-cached [dir: path, key: string]: nothing -> nothing {
    mkdir ($dir | path join quickshell) ($dir | path join state toggles)
    $BERLIN_COORDS | save ($dir | path join state toggles weather-location.coords)

    let file = $dir | path join quickshell weather-alerts.json
    let now = date now | into int | $in // 1_000_000_000

    reply [{event: storm, startsAt: null, endsAt: ($now + 60)} {event: old, startsAt: null, endsAt: ($now - 60)}]
    | insert key $key | to json -r | save $file
    ^touch -d "-5 min" $file

    let got = with-env {XDG_CACHE_HOME: $dir, XDG_STATE_HOME: ($dir | path join state)} {
        ^$nu.current-exe --no-config-file $WEATHER alerts | from json
    }

    assert (not ($dir | path join quickshell weather-place.json | path exists)) "a cache hit looked the place up"
    assert (($got.alerts | get -o endsAt) == [($now + 60)]) $"cache hit: ($got | to nuon)"
}

# The warnings' feed behind the loopback: answers any path with $1/status and $1/body, logs each path to $1/asked.
const FEED_FAKE = r#'
import http.server, pathlib, sys
root = pathlib.Path(sys.argv[1])

class Feed(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        with (root / "asked").open("a") as asked:
            asked.write(self.path + "\n")
        body = (root / "body").read_bytes()
        self.send_response(int((root / "status").read_text()))
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *words):
        pass

server = http.server.HTTPServer(("127.0.0.1", 0), Feed)
(root / "port.part").write_text(str(server.server_port))
(root / "port.part").rename(root / "port")
server.serve_forever()
'#
const FEED_URL = '"https://feeds.meteoalarm.org/api/v1/warnings/feeds-{slug}"'
const FEED_PATH = "/feeds-germany"

# One nationwide warning in the feed's own shape.
def feed-of [event: string, ends_at: datetime]: nothing -> string {
    assert ($event != "") "feed-of: an event without a name cannot be told from another"
    assert ($ends_at > (date now)) $"feed-of: ($event) is over, the reply drops it"
    {warnings: [{alert: {info: [{
        language: en, event: $event, expires: ($ends_at | format date "%+"), area: [{areaDesc: Berlin}]
        parameter: [{valueName: awareness_level, value: "3; orange; Severe"}]
    }]}}]} | to json --raw
}

# What the api answers over a feed an hour old: an error keeps the cached warnings, only a list of warnings replaces it.
def weather-feed-checks [root: path, key: string]: nothing -> list<record> {
    let dir = $root | path join feed
    let widgets = $dir | path join config plugins bar widgets
    let feed_cache = $dir | path join quickshell weather-alerts-feed-germany.json
    mkdir $widgets ($dir | path join config scripts) ($dir | path join quickshell) ($dir | path join state toggles)
    ^cp --recursive ($TREE | path join scripts lib) ($dir | path join config scripts)
    $BERLIN_COORDS | save ($dir | path join state toggles weather-location.coords)
    {address: {country_code: de, state: Berlin}, key: $key} | to json | save ($dir | path join quickshell weather-place.json)

    $FEED_FAKE | save ($dir | path join feed.py)
    let server = job spawn { ^python3 -I ($dir | path join feed.py) $dir | complete }
    1..100 | each { if not ($dir | path join port | path exists) { sleep 50ms } } | ignore
    let port = open --raw ($dir | path join port)
    let source = open --raw $WEATHER
    assert ($source | str contains $FEED_URL) $"weather-feed-checks: weather.nu asks another address than ($FEED_URL)"
    let copy = $widgets | path join weather.nu
    let loopback = $'"http://127.0.0.1:($port)/feeds-{slug}"'
    $source | str replace $FEED_URL $loopback | save $copy
    assert (open --raw $copy | str contains $loopback) "weather-feed-checks: the copy would ask the real feed"

    let ends_at = (date now) + 1day
    let cached = feed-of Storm $ends_at
    let rows = [
        [case status body want];
        ["a json error" 500 '{"error": "internal", "status": 500}' {events: [Storm], kept: true}]
        ["an html error" 503 "<html>Service Unavailable</html>" {events: [Storm], kept: true}]
        ["an empty body" 502 "" {events: [Storm], kept: true}]
        ["warnings that are no list" 200 '{"warnings": null}' {events: [Storm], kept: true}]
        ["a refusal where the list belongs" 429 '{"warnings": "too many requests"}' {events: [Storm], kept: true}]
        ["a new warning" 200 (feed-of Flood $ends_at) {events: [Flood], kept: false}]
        ["all calm" 200 '{"warnings": []}' {events: [], kept: false}]
    ] | each {|row|
        rm --force ($dir | path join quickshell weather-alerts.json) ($dir | path join asked)
        $cached | save --force $feed_cache
        ^touch --date "-1 hour" $feed_cache
        $row.status | into string | save --force ($dir | path join status)
        $row.body | save --force ($dir | path join body)

        let env_scratch = {XDG_CACHE_HOME: $dir, XDG_STATE_HOME: ($dir | path join state), DOTFILES: $REPO}
        let run = with-env $env_scratch { ^$nu.current-exe --no-config-file $copy alerts | complete }
        let reply = try { $run.stdout | from json } catch { {error: $run.stderr} }
        check $"weather: the feed answers with ($row.case)" ($row.want | insert asked [$FEED_PATH]) {
            events: ($reply.alerts? | default [] | each { $in.event })
            kept: ((open --raw $feed_cache) == $cached)
            asked: (try { open --raw ($dir | path join asked) | lines } catch { [] })
        }
    }
    job kill $server
    $rows
}

# 100 W sampled every 2 s: a normal tick, 8 h of suspend inside one, and a clock set back.
def energy-checks []: nothing -> list<record> {
    assert ((sample-wh 0 1800 2000) == 0) "energy-checks: no power drawn still counts energy"
    assert ((sample-wh 200 1800 2000) > (sample-wh 100 1800 2000)) "energy-checks: more power does not count more energy"
    [
        (check "energy: a tick" (sample-wh 100 1800 2000 | math round --precision 4) 0.05)
        (check "energy: a suspend" (sample-wh 100 28_800_000 2000 | math round --precision 4) 0.1111)
        (check "energy: a clock set back" (sample-wh 100 (-3_600_000) 2000 | math round --precision 4) 0.0)
    ]
}

def units [root: path]: nothing -> list<record> {
    let weather = if (missing [magick] | is-empty) { weather-checks $root } else { tier-skip "weather" "needs magick" }
    let feed = if (missing [python3 uconv] | is-empty) {
        weather-feed-checks $root (place-key $BERLIN.lat $BERLIN.lon)
    } else { tier-skip "weather feed" "needs python3 and uconv" }
    (drive-checks) ++ (energy-checks) ++ (audio-output-checks) ++ (homelab-checks $root) ++ $weather ++ $feed
}

const ART_BLUE = "#2050E0"

def art-accent-checks [dir: path]: nothing -> list<record> {
    mkdir $dir
    let cache = $dir | path join cache

    let accent = {|file|
        let run = ^nu --no-config-file $ART_ACCENT --cache-dir $cache $file | complete
        if $run.exit_code != 0 { $"exit ($run.exit_code): ($run.stderr)" } else { $run.stdout }
    }

    let image = {|name, args|
        let file = $dir | path join $name
        ^magick ...$args $file
        assert ($file | path exists) $"art-accent-checks: magick wrote no ($name)"
        $file
    }
    let red = do $image red.png [-size 100x100 xc:#FF0000]
    let grey_blue = do $image grey-blue.png [-size 100x100 xc:#808080 -fill $ART_BLUE -draw "rectangle 10,10 39,39"]
    let black = do $image black.png [-size 100x100 xc:#000000]
    let jpeg = do $image red.jpg [-size 100x100 xc:#FF0000]

    let svg = $dir | path join red.svg
    '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10" fill="#FF0000"/></svg>' | save $svg

    let rows = [
        (check "art accent: solid red" "#FF0000" (do $accent $red))
        (check "art accent: grey with a blue patch" $ART_BLUE (do $accent $grey_blue))
        (check "art accent: pure black" "" (do $accent $black))
        (check "art accent: missing file" "" (do $accent ($dir | path join none.png)))
        (check "art accent: not a raster cover" "" (do $accent $svg))
        (check "art accent: jpeg, lossy red" "#FE0000" (do $accent $jpeg))
    ]

    let entry = $cache | path join (open --raw $red | hash md5)
    assert ($entry | path exists) $"art-accent-checks: no cache entry ($entry) to replace"
    "#123456" | save --force $entry
    $rows ++ [(check "art accent: cached per content" "#123456" (do $accent $red))]
}

const CAPTURE_STUBS = [notify-send quickshell systemctl systemd-run]

def stubs-logging [bin: path, names: list<string>, log: string]: nothing -> nothing {
    stubs-save $bin ($names | each {|name| {$name: $"echo \"($name) $*\" >> ($log)"} } | into record) --shebang "#!/bin/sh"
    for name in $names { assert ($bin | path join $name | path exists) $"stubs-logging: ($name) would reach the real program" }
}

# capture.nu keeps every word as typed (flags, true, null, numbers) and notifies a failure with the typed line
def capture-checks [root: path]: nothing -> list<record> {
    let bin = $root | path join bin
    let log = $root | path join calls.log

    mkdir $bin ($root | path join task) ($root | path join home) ($root | path join run)
    stubs-logging $bin $CAPTURE_STUBS $log
    $"data.location=($root)/task\nnews.version=3.4.1\n" | save ($root | path join taskrc)

    let env_test = {
        PATH: ([$bin] ++ $env.PATH), HOME: ($root | path join home), XDG_RUNTIME_DIR: ($root | path join run)
        XDG_CONFIG_HOME: ($root | path join home .config), XDG_STATE_HOME: ($root | path join home .local state)
        TASKRC: ($root | path join taskrc), TASKDATA: ($root | path join task)
    }

    let cases = [
        [words want];
        [[fix the "-v" flag] "fix the -v flag"]
        [["true" story] "true story"]
        [["null" pointer bug] "null pointer bug"]
        [[fix "-Wall" "--help" "0123" "1e3"] "fix -Wall --help 0123 1e3"]
    ]

    with-env $env_test {
        let notifier = which notify-send | get 0.path
        assert equal $notifier ($bin | path join notify-send) "capture-checks: a notification would reach the live session"
        let exits = $cases | each {|c| (^nu --no-config-file $CAPTURE task ...$c.words | complete).exit_code }
        let stored = ^task rc.verbose=nothing rc.json.array=on export | from json | get description
        let note = ^nu --no-config-file $CAPTURE note try --dry-run first | complete
        let inbox = $root | path join home sync notes inbox.md
        let bad = ^nu --no-config-file $CAPTURE task due:notadate thing | complete
        let noted = ($inbox | path exists) and (open --raw $inbox | str contains "try --dry-run first")
        let reported = open --raw $log | str contains "+ due:notadate thing"

        [
            (check "capture: every task stored" ($cases | each { 0 }) $exits)
            (check "capture: words as typed" ($cases | get want) $stored)
            (check "capture: note as typed" [0 true] [$note.exit_code $noted])
            (check "capture: a failed task notified with its line" [true true] [($bad.exit_code != 0) $reported])
        ]
    }
}

const SCREENSHOT_LOGGERS = [busctl notify-send]
# hyprctl answers for one focused output, grim writes a one-byte image to its last argument
# its freeze, a hyprpicker that runs until killed; grim notes whether that freeze still held when it read the screen
const SCREENSHOT_FREEZE = "sleep 31.7"
const SCREENSHOT_STUBS = {
    hyprctl: r#'case "$*" in
  *layers*) echo '{"DP-1": {"levels": {"3": [{"namespace": "hyprpicker"}]}}}' ;;
  *) echo '[{"name": "DP-1", "focused": true}]' ;;
esac'#
    hyprpicker: $"touch \"$XDG_RUNTIME_DIR/.hyprpicker_test\"; exec ($SCREENSHOT_FREEZE)"
    slurp: 'echo "0,0 10x10"'
    grim: 'pgrep -f "$FREEZE" > /dev/null && echo "grim frozen $*" >> "$LOG"; echo "grim $*" >> "$LOG"; for last; do :; done; printf x > "$last"'
    wl-copy: 'cat > /dev/null; echo "wl-copy $*" >> "$LOG"'
}

# screenshot.nu saves at the fast png level, copies, and shows no toast on success; a region reads the frozen frame
def screenshot-checks [root: path]: nothing -> list<record> {
    let bin = $root | path join bin
    let log = $root | path join calls.log
    let run = $root | path join run
    let home = $root | path join home
    mkdir $run $home
    stubs-logging $bin $SCREENSHOT_LOGGERS $log
    stubs-save $bin $SCREENSHOT_STUBS --shebang "#!/bin/sh"

    let env_test = {
        PATH: ([$bin] ++ $env.PATH), HOME: $home, XDG_RUNTIME_DIR: $run, LOG: $log, FREEZE: $SCREENSHOT_FREEZE
        XDG_CACHE_HOME: ($home | path join .cache)
    }

    with-env $env_test {
        for tool in ($SCREENSHOT_LOGGERS ++ ($SCREENSHOT_STUBS | columns)) {
            assert equal (which $tool | get 0.path) ($bin | path join $tool) $"screenshot-checks: ($tool) would reach the live session"
        }
        let r = ^nu --no-config-file $SCREENSHOT output | complete
        let calls = open --raw $log | lines
        let shot = ls ($home | path join pictures screenshots) | get 0?.name | default ""

        [
            (check "screenshot: saved and copied" [0 true true] [$r.exit_code ($shot != "") ("wl-copy --type image/png" in $calls)])
            (check "screenshot: fast png level" true ($calls | any { $in starts-with "grim -l 1 -o DP-1" }))
            (check "screenshot: no toast on success" false ($calls | any { $in starts-with "notify-send" }))
        ]
    } | append (with-env $env_test {
        let r = ^nu --no-config-file $SCREENSHOT region | complete
        let frozen = open --raw $log | lines | where $it starts-with "grim frozen -l 1 -g 0,0 10x10"
        let left = ^pgrep -f $SCREENSHOT_FREEZE | complete
        let buffers = glob ($run | path join ".hyprpicker_*") | length

        [(check "screenshot: region read from the frozen frame, freeze ended, its buffers gone" [0 1 1 0]
            [$r.exit_code ($frozen | length) $left.exit_code $buffers])]
    })
}

const REMINDER_LOGGERS = [notify-send quickshell pw-play]

const REMINDER_SYSTEMD_RUN = '#!/usr/bin/env -S nu --no-config-file
def --wrapped main [...args] {
    let args = $args | each { into string }
    $"systemd-run ($args | str join " ")\n" | save --append ($env.FAKE | path join calls.log)
    if ($env.FAIL_RUN? | default "") == "1" { print --stderr "Failed to start transient timer unit"; exit 1 }
    let unit = $args | where $it starts-with "--unit=" | first | str replace "--unit=" ""
    let calendar = $args | where $it starts-with "--on-calendar=" | first | str replace "--on-calendar=" ""
    mkdir ($env.FAKE | path join units)
    {unit: $"($unit).timer", activates: $"($unit).service", next: (($calendar | into datetime | into int) // 1000)}
    | to json -r | save -f ($env.FAKE | path join units $"($unit).json")
}
'

const REMINDER_SYSTEMCTL = '#!/usr/bin/env -S nu --no-config-file
def --wrapped main [...args] {
    let args = $args | each { into string }
    let units = $env.FAKE | path join units
    if "list-timers" in $args {
        print (glob ($units | path join *.json) | each { open $in } | to json -r)
    } else if "stop" in $args {
        for timer in ($args | where $it ends-with ".timer") { rm -f ($units | path join ($timer | str replace ".timer" ".json")) }
    } else if "is-active" in $args {
        let timer = $args | where $it ends-with ".timer" | first | str replace ".timer" ".json"
        if not ($units | path join $timer | path exists) { exit 3 }
    }
}
'

def reminder [...args: string]: nothing -> record {
    assert ("FAKE" in $env) "reminder: outside the scenario's env this would set a real timer"
    ^nu --no-config-file $REMINDER ...$args | complete
}

def calls [root: path]: nothing -> string { open --raw ($root | path join fake calls.log) }

def calls-reset [root: path]: nothing -> nothing { "" | save -f ($root | path join fake calls.log) }

def pending [root: path]: nothing -> table {
    let reminders = open ($root | path join run quickshell-reminders.json) | get reminders
    assert equal ($reminders | get unit | uniq | length) ($reminders | length) "pending: a unit listed twice"
    $reminders
}

# The unit behind the one pending reminder of that name.
def unit-of [root: path, label: string]: nothing -> string {
    let named = pending $root | where label == $label
    assert (($named | length) == 1) $"($named | length) reminders named ($label) among (pending $root | get label | to nuon)"
    $named.0.unit
}

def records [root: path]: nothing -> list<string> {
    glob ($root | path join state quickshell reminders *.json) | each { path parse | get stem }
}

# a reboot takes the timers and the runtime index; one record has passed while the machine was off
def reminder-reboot-scenario [root: path]: nothing -> nothing {
    rm -rf ($root | path join fake units) ($root | path join run quickshell-reminders.json)
    let missed = "quickshell-reminder-7m-1"
    let record = $root | path join state quickshell reminders $"($missed).json"
    {unit: $missed, at: 1700000000, message: "laundry"} | to json -r | save $record

    assert ((reminder rearm).exit_code == 0) "rearm"
    let labels = pending $root | get label | sort
    assert (($labels | length) == 3) $"rearmed ($labels | to nuon)"
    assert ("-5 degrees" in $labels) $"the renamed one is not among ($labels | to nuon)"
    assert ("laundry" in $labels) $"the missed one is not among ($labels | to nuon)"
    calls-reset $root
    assert ((reminder rearm).exit_code == 0) "a second rearm"
    assert (not (calls $root | str contains "systemd-run")) "rearm re-armed a running timer"

    calls-reset $root
    assert ((reminder _fire $missed).exit_code == 0) "missed fire"
    assert (calls $root | str contains '"body":"missed at ') $"the alert does not say it is late: (calls $root)"
    assert ($missed not-in (records $root)) "missed fire left its record"
    assert (calls $root | str contains "notify-send -a alert -u critical") "fallback not a kept critical alert"
}

# reminder.nu's wall-clock timers, a record per reminder, the rearm after a reboot; systemd faked by a units dir
def reminder-scenario [root: path]: nothing -> nothing {
    let bin = $root | path join bin
    mkdir $bin ($root | path join fake) ($root | path join run) ($root | path join state) ($root | path join home .config)
    ^ln -s $TREE ($root | path join home .config quickshell)

    stubs-save $bin {systemd-run: $REMINDER_SYSTEMD_RUN, systemctl: $REMINDER_SYSTEMCTL}

    stubs-logging $bin $REMINDER_LOGGERS '"$FAKE/calls.log"'
    calls-reset $root

    let env_test = {
        PATH: ([$bin] ++ $env.PATH), HOME: ($root | path join home), XDG_RUNTIME_DIR: ($root | path join run)
        XDG_STATE_HOME: ($root | path join state), XDG_CONFIG_HOME: ($root | path join home .config)
        FAKE: ($root | path join fake)
    }

    with-env $env_test {
        for tool in [systemd-run systemctl] {
            assert equal (which $tool | get 0.path) ($bin | path join $tool) $"reminder-scenario: ($tool) would set a real timer"
        }
        let set = reminder 5 tea
        assert ($set.exit_code == 0) $"set: ($set.stderr)"
        let armed = calls $root
        let wall_clock = '--on-calendar=\d{4}-\d\d-\d\d \d\d:\d\d:\d\d UTC --timer-property=AccuracySec=1s'
        assert ($armed =~ $wall_clock) $"not wall-clock: ($armed)"
        assert (not ($armed | str contains "--on-active")) "monotonic timer armed"

        assert ((reminder 1 "--" "--call mom").exit_code == 0) "a message starting with -- not set"
        let in_two_hours = (date now | into int) // 1_000_000_000 + 7200 | into string
        assert ((reminder at $in_two_hours).exit_code == 0) "at not set"
        assert ((reminder at "5").exit_code != 0) "a past at was set"
        let labels = pending $root | get label | sort
        assert (($labels | length) == 3) $"set three, listed ($labels | to nuon)"
        assert ($labels.0 == "--call mom") $"labels ($labels | to nuon)"
        assert ($labels.1 starts-with "reminder at ") $"a nameless reminder is named ($labels.1)"
        assert ($labels.2 == "tea") $"labels ($labels | to nuon)"
        assert ((records $root | length) == 3) "records not kept"

        let tea = unit-of $root tea
        assert ((reminder rename $tea "--" "-5 degrees").exit_code == 0) "rename"
        assert ((reminder cancel quickshell-reminder-1m-0).exit_code != 0) "cancel of a missing reminder succeeded"
        let call = unit-of $root "--call mom"
        assert ((reminder cancel $call).exit_code == 0) "cancel"
        assert ($call not-in (records $root)) "cancel left its record"

        # a message starting with - reaches the alert card whole
        assert ((reminder 4 "--" "--call dad").exit_code == 0) "a second message starting with -- not set"
        let dad = unit-of $root "--call dad"
        calls-reset $root
        let fired = reminder _fire $dad
        assert ($fired.exit_code == 0) $"fire of a -- message: ($fired.stderr)"
        assert (calls $root | str contains '"title":"--call dad"') $"fire lost the title: (calls $root)"
        assert (calls $root | str contains '"message":"--call dad"') $"fire lost the message: (calls $root)"
        assert ($dad not-in (records $root)) "fire left its record"

        # a lone true, false or null word is a name, not a bool or null
        assert ((reminder 2 "--" "true").exit_code == 0) "a message true not set"
        let word = unit-of $root "true"
        assert ((reminder rename $word "--" "null").exit_code == 0) "rename to null"
        assert ("null" in (pending $root | get label)) "rename to null lost"
        assert ((reminder cancel $word).exit_code == 0) "cancel of the true reminder"

        # a word such as --x=(cmd) after -- is the name, never evaluated as nu code
        assert ((reminder 2 "--" "--x=(1 + 1)").exit_code == 0) "a message --x=(1 + 1) not set"
        let code = unit-of $root "--x=(1 + 1)"
        assert ((reminder rename $code "--" "--y=(2 + 2)").exit_code == 0) "rename to --y=(2 + 2)"
        assert ("--y=(2 + 2)" in (pending $root | get label)) $"--y=\(2 + 2\) evaluated: (pending $root | get label | to nuon)"
        assert ((reminder cancel $code).exit_code == 0) "cancel of the --x reminder"

        reminder-reboot-scenario $root

        let before = records $root
        calls-reset $root
        let unarmed = with-env {FAIL_RUN: "1"} { reminder 3 pizza }
        assert ($unarmed.exit_code != 0) "a failed arm exits 0"
        assert ((records $root) == $before) $"a failed arm left a record: (records $root | to nuon)"
        assert (calls $root | str contains "Reminder not set") $"a failed arm not reported: (calls $root)"

        let clock = (date now) + 2hr | format date '%H:%M'
        let dentist = ^nu --no-config-file $CAPTURE remind $clock dentist | complete
        assert ($dentist.exit_code == 0) $"capture remind ($clock): ($dentist.stderr)"
        assert ("dentist" in (pending $root | get label)) $"capture remind ($clock) lost its name"
        let ten = ^nu --no-config-file $CAPTURE remind 10min tea | complete
        assert ($ten.exit_code == 0) $"capture remind 10min: ($ten.stderr)"
    }
}

const OBS_CONNECTS = 20
# obs-websocket behind websocat, a connection each: it logs every op past the handshake to $ROOT/ops, refuses the
# request types in $ROOT/refused and leaves those in $ROOT/dropped out of its answer
const OBS_FAKE = r#'
const ANSWERS = {
    GetStats: {activeFps: 59.94, cpuUsage: 2.5}
    GetStreamStatus: {outputActive: true, outputTimecode: "01:01:05.500", outputTotalFrames: 200, outputSkippedFrames: 3}
    GetRecordStatus: {outputActive: false, outputTimecode: "00:00:00.000"}
    GetVirtualCamStatus: {outputActive: true}
    GetReplayBufferStatus: {outputActive: true}
    GetCurrentProgramScene: {currentProgramSceneName: Main}
    GetSceneList: {scenes: [{sceneName: Break} {sceneName: Main}]}
    GetProfileList: {currentProfileName: Streaming}
    GetInputList: {inputs: [{inputName: Firefox}]}
    GetSceneCollectionList: {currentSceneCollectionName: Layout}
    CallVendorRequest: {}
}

let refused = {|| open --raw ($env.ROOT | path join refused) | lines }
let dropped = {|| open --raw ($env.ROOT | path join dropped) | lines }
let result = {|request|
    let type = $request.requestType
    let data = match $type {
        GetInputMute => {inputMuted: ($request.requestData.inputName == "Mic/Aux")}
        GetInputVolume => {inputVolumeMul: (if $request.requestData.inputName == "Firefox" { 0.25 } else { 1.0 })}
        GetPersistentData => {slotValue: (try { open ($env.ROOT | path join slot.json) } catch { null })}
        SetPersistentData => { $request.requestData.slotValue | to json | save --force ($env.ROOT | path join slot.json); {} }
        _ => ($ANSWERS | get $type)
    }
    {requestType: $type, requestId: $request.requestId, requestStatus: {result: true, code: 100}, responseData: $data}
    | if $type in (do $refused) { reject responseData | update requestStatus {result: false, code: 604} } else { $in }
}

{op: 0, d: {rpcVersion: 1}} | to json -r | print
^cat | lines | each {|line|
    let message = $line | from json
    if $message.op != 1 { $"($message.op)\n" | save --append ($env.ROOT | path join ops) }
    match $message.op {
        1 => {op: 2, d: {negotiatedRpcVersion: 1}}
        6 => {op: 7, d: (do $result $message.d)}
        8 => {op: 9, d: {
            requestId: $message.d.requestId
            results: ($message.d.requests | where requestType not-in (do $dropped) | each {|request| do $result $request })
        }}
    } | to json -r | print
} | ignore'#
# what the fake leaves unanswered, and what one snapshot then gives
const OBS_CASES = [
    [case refused dropped want];
    ["everything answered" "" "" {streaming: true, virtualcam: true, replayBuffer: true}]
    ["no virtualcam, no replay buffer" "GetVirtualCamStatus\nGetReplayBufferStatus" ""
        {streaming: true, virtualcam: false, replayBuffer: false}]
    ["the stream's status refused" GetStreamStatus "" {error: "GetStreamStatus unanswered"}]
    ["the stream's status left out" "" GetStreamStatus {error: "GetStreamStatus unanswered"}]
    ["the recording's status refused" GetRecordStatus "" {error: "GetRecordStatus unanswered"}]
    ["the recording's status left out" "" GetRecordStatus {error: "GetRecordStatus unanswered"}]
]
const OP_REQUEST_BATCH = 8

# The stream layout's state after each command of the widget, at 1000000 ms; null changes nothing.
def layout-checks []: nothing -> list<record> {
    let none = {timer: null, subject: s, channel: c}
    let runs = $none | update timer {totalMs: 300000, leftMs: 300000, endMs: 1200000}
    let paused = $none | update timer {totalMs: 300000, leftMs: 200000, endMs: null}
    assert ($runs.timer.endMs - 1000000 == $paused.timer.leftMs) "layout-checks: the two timers stand at different times"
    let cases = [
        [case state message want];
        [start $none {timer: start, minutes: 5} {totalMs: 300000, leftMs: 300000, endMs: 1300000}]
        [pause $runs {timer: pause} $paused.timer]
        [resume $paused {timer: pause} {totalMs: 300000, leftMs: 200000, endMs: 1200000}]
        ["a minute more" $runs {timer: move, minutes: 1} {totalMs: 360000, leftMs: 260000, endMs: 1260000}]
        ["a minute less while paused" $paused {timer: move, minutes: -1} {totalMs: 240000, leftMs: 140000, endMs: null}]
        ["less than is left" $runs {timer: move, minutes: -9} {totalMs: 0, leftMs: 0, endMs: 1000000}]
        [hide $runs {timer: hide} null]
    ]
    let refused = [{timer: start, minutes: 0} {timer: start, minutes: 601} {timer: pause} {timer: bogus} {channel: "a b"} {}]
    let timers = $cases | each {|c| check $"layout: ($c.case)" $c.want (layout-next $c.state $c.message 1000000 | get timer) }
    assert (($timers | length) == ($cases | length)) "layout-checks: a case was skipped"
    $timers ++ [(check "layout: what it refuses" [] ($refused | where (layout-next $none $it 1000000) != null))]
}

# One snapshot of the fake obs per case, over one connection: its state or error, and the round trips it took.
def obs-snapshot-checks [root: path, port: int]: nothing -> list<record> {
    assert (($root | path type) == dir) $"obs-snapshot-checks: no ($root) to log to"
    let fake = $root | path join fake.nu
    $OBS_FAKE | save $fake
    for name in [ops refused dropped] { "" | save ($root | path join $name) }
    let server = job spawn {
        with-env {ROOT: $root} { ^websocat --text $"ws-l:127.0.0.1:($port)" $"cmd:exec nu --no-config-file '($fake)'" | complete }
    }

    let probe = $"use ($TREE | path join plugins/bar/widgets/obs-status.nu) [obs-connect snapshot socket-close]\n" + r#'
        # the server needs a moment to listen: null rows drop out, the first socket ends the wait
        let connected = 1..100 | each { let socket = obs-connect; if $socket == null { sleep 50ms }; $socket } | first
        let got = $env.CASES | from nuon | each {|case|
            "" | save --force ($env.ROOT | path join ops)
            $case.refused | save --force ($env.ROOT | path join refused)
            $case.dropped | save --force ($env.ROOT | path join dropped)
            let state = try { snapshot $connected } catch {|e| {error: $e.msg} }
            {state: $state, ops: (open --raw ($env.ROOT | path join ops) | lines | into int)}
        }
        socket-close $connected
        $got | to json -r'#
    # the bar's own run: a command on its stdin, then the state it prints
    let helper = $TREE | path join plugins/bar/widgets/obs-status.nu
    let layout_run = {||
        # the last case's refusals would have it reconnect forever
        for name in [refused dropped] { "" | save --force ($root | path join $name) }
        let lines = [
            {cmd: layout, subject: " Sheaves "}
            {cmd: layout, channel: "https://twitch.tv/Some_One/"}
            {cmd: layout, timer: start, minutes: 5}
        ] | each { to json -r } | str join "\n"
        with-env {XDG_CONFIG_HOME: $root, XDG_STATE_HOME: $root, ROOT: $root} { $lines | ^timeout 20 nu --no-config-file $helper | complete }
    }
    let cases = $OBS_CASES | to nuon
    let run = with-env {XDG_CONFIG_HOME: $root, ROOT: $root, CASES: $cases} { ^nu --no-config-file -c $probe | complete }
    let shown = do $layout_run | get stdout | lines | last | from json | get layout
    job kill $server
    if $run.exit_code != 0 { return [(check "obs: snapshots of the fake" null ($run.stderr | str trim))] }
    let got = $run.stdout | from json
    assert equal ($got | length) ($OBS_CASES | length) "obs-snapshot-checks: a case without its snapshot"

    let states = $OBS_CASES | zip $got | each {|pair|
        check $"obs: snapshot, ($pair.0.case)" $pair.0.want ($pair.1.state | select --optional ...($pair.0.want | columns))
    }
    let full = $got.0.state | select --optional streamSeconds dropPct fps scene scenes mutes volumes
    $states ++ [
        (check "obs: every field of a snapshot" {
            streamSeconds: 3665
            dropPct: 1.5
            fps: 59.9
            scene: Main
            scenes: [Main Break]
            mutes: {Mic: true, Desktop: false, Game: false, Firefox: false}
            volumes: {Mic: 1.0, Desktop: 1.0, Game: 1.0, Firefox: 0.25}
        } $full)
        (check "obs: the layout before any command" {timer: null, subject: "", channel: ""} $got.0.state.layout)
        (check "obs: the layout's commands reach obs and come back" ["Sheaves" some_one 300000]
            [$shown.subject $shown.channel $shown.timer.totalMs])
        ...(layout-checks)
        (check "obs: a snapshot is two round trips" [$OP_REQUEST_BATCH $OP_REQUEST_BATCH] $got.0.ops)
    ]
}

# obs-websocket away: obs-connect spawns nothing, and a socket whose websocat failed leaves no stdin thread behind.
def obs-checks [root: path]: nothing -> list<record> {
    if (missing [websocat] | is-not-empty) { return (tier-skip obs "needs websocat") }
    let port = port
    let config = $root | path join obs-studio/plugin_config/obs-websocket/config.json
    mkdir ($config | path dirname)
    {server_enabled: true, server_port: $port} | save $config
    let probe = $"use ($TREE | path join plugins/bar/widgets/obs-status.nu) [obs-connect socket-open]\n" + r#'
        let before = ls /proc/self/task | length
        let count = $env.OBS_CONNECTS | into int
        let sockets = 1..$count | each { obs-connect } | compact
        1..$count | each { socket-open ($env.OBS_PORT | into int); job recv --timeout 5sec } | ignore
        sleep 200ms
        {sockets: ($sockets | length), threads: ((ls /proc/self/task | length) - $before)} | to json -r'#
    let env_probe = {XDG_CONFIG_HOME: $root, OBS_PORT: $port, OBS_CONNECTS: $OBS_CONNECTS}
    let got = with-env $env_probe { ^nu --no-config-file -c $probe | complete }
    let counts = try { $got.stdout | from json } catch { $got.stderr | str trim }
    [
        (check $"obs: ($OBS_CONNECTS) connects to a closed port spawn nothing and leak no thread" {sockets: 0, threads: 0} $counts)
        ...(obs-snapshot-checks $root $port)
    ]
}

def scripts-run [root: path]: nothing -> list<record> {
    let art = if (missing [magick] | is-empty) { art-accent-checks ($root | path join art) } else { tier-skip "art accent" "needs magick" }
    let capture = if (missing [task] | is-empty) { capture-checks ($root | path join capture) } else { tier-skip "capture" "needs task" }
    let screenshot = screenshot-checks ($root | path join screenshot)
    let obs = obs-checks ($root | path join obs)
    let reminders = attempt "reminder: set, rename, cancel, fire, rearm" {|| reminder-scenario ($root | path join reminder) }
    $art ++ $capture ++ $screenshot ++ $obs ++ [$reminders]
}

# QML trouble in a quickshell log: a type that failed, a binding that threw or could not land
const QML_ERROR = '\bERROR\b|TypeError|ReferenceError|is not a type|Unable to assign|non-existent property|unavailable'
# environment, not the shell: no pipewire offline
const QML_ERROR_EXPECTED = 'pipewire context'
# PrivacyIndicator binds Pipewire's nodes: without a pipewire context its subtypes fail to build (the live bar has one)
const QML_ERROR_NO_PIPEWIRE = 'indicators/(Camera|ScreenShare)\.qml\[\d+:\d+\]: PrivacyIndicator is not a type'
const SESSION_TOOLS = [quickshell dbus-run-session unshare]

# QML errors in a log; PrivacyIndicator's only count while pipewire was there to bind
def qml-errors [log: string]: nothing -> list<string> {
    let errors = $log | lines | where $it =~ $QML_ERROR and $it !~ $QML_ERROR_EXPECTED
    let offline = $log | str contains $QML_ERROR_EXPECTED
    $errors | where { not $offline or $in !~ $QML_ERROR_NO_PIPEWIRE } | str trim
}

# The hover panel is a PanelWindow, which has no backend offscreen: an Item with its interface, initializers dropped.
def hover-panel-stub []: nothing -> string {
    let source = open --raw ($TREE | path join Ui HoverPanel.qml) | lines
    let plain = [bool int real double string color url var]

    let props = $source | parse --regex '^  (?:required )?(?:readonly )?property (?<type>\S+) (?<name>\w+)' | each {|p|
        $"  property (if $p.type in $plain { $p.type } else { 'var' }) ($p.name)"
    }
    let signals = $source | where $it =~ '^  signal '
    let functions = $source | parse --regex '^  function (?<name>\w+)\((?<args>[^)]*)\)' | each { $"  function ($in.name)\(($in.args)\) {}" }
    assert ($props | is-not-empty) "hover-panel-stub: no property read, every widget would fail on its bindings"
    assert ($functions | is-not-empty) "hover-panel-stub: no function read, HoverPanel.qml is indented otherwise"

    [
        "import QtQuick" "" "Item {" "  visible: false" "  default property alias body: inner.data" "  Item { id: inner }"
        ...$props ...$signals ...$functions "}" ""
    ] | str join "\n"
}

# every bar widget in one offscreen shell copy, quitting once all are made
def widgets-load [root: path]: nothing -> list<record> {
    if (missing $SESSION_TOOLS | is-not-empty) { return (tier-skip widgets $"needs ($SESSION_TOOLS | str join ', ')") }

    let shell = $root | path join shell
    ^cp --recursive $TREE $shell
    assert ($shell | path join Ui HoverPanel.qml | path exists) "widgets-load: no HoverPanel.qml in the copy, the stub replaces nothing"
    hover-panel-stub | save --force ($shell | path join Ui HoverPanel.qml)

    let widgets = widget-names

    [
        "import QtQuick" "import Quickshell" "import \"plugins/bar/widgets\"" "" "ShellRoot {" "  Item {"
        ...($widgets | each { $"    ($in) {}" })
        "  }" "  Component.onCompleted: {" "    console.log(\"WIDGETS LOADED\")"
        "    Qt.callLater(() => { console.log(\"WIDGETS QUIT\"); Qt.quit() })" "  }" "}" ""
    ] | str join "\n" | save --force ($shell | path join shell.qml)

    let run = session-run $root $WIDGETS_WAIT_MAX [quickshell --no-color -p $shell]
    # the teardown after the quit unbinds what it destroys: only the lines before it count
    let log = $run.stdout + $run.stderr | split row "WIDGETS QUIT" | first

    let got = {made: ($log | str contains "WIDGETS LOADED"), exit: $run.exit_code}
    [
        (check $"widgets: all ($widgets | length) made, then quit" {made: true, exit: 0} $got)
        (check "widgets: no QML error" [] (qml-errors $log))
    ]
}

# ":" in the launcher: the clipboard takes its place while the one scrim behind both stays dimmed
const OVERLAY_SWITCH = 'import QtQuick
import Quickshell
import qs.Commons
import qs.Ui
import "plugins/appsearch"
import "plugins/clipboard"

ShellRoot {
  id: shell
  property real dimmedMin: 1
  property bool switched: false

  function state() {
    return { launcher: launcher.opened, clipboard: clipboard.opened, scrims: Overlays.shown.length, progress: Overlays.progress }
  }

  ScrimLayer {}
  Clipboard { id: clipboard }
  AppSearch { id: launcher; onClipboardRequested: clipboard.open() }

  Connections {
    target: Overlays
    function onProgressChanged() { if (shell.switched) shell.dimmedMin = Math.min(shell.dimmedMin, Overlays.progress) }
  }

  SequentialAnimation {
    running: true
    ScriptAction { script: launcher.open() }
    PauseAnimation { duration: 600 }
    ScriptAction { script: { console.log("OPENED " + JSON.stringify(shell.state())); shell.switched = true; launcher.setFilter(":") } }
    PauseAnimation { duration: 600 }
    ScriptAction { script: {
      console.log("SWITCHED " + JSON.stringify(Object.assign(shell.state(), { dimmed: shell.dimmedMin > 0.85 })) + " min " + shell.dimmedMin)
      shell.switched = false
      clipboard.close()
    } }
    PauseAnimation { duration: 600 }
    ScriptAction { script: { console.log("CLOSED " + JSON.stringify(shell.state())); Qt.quit() } }
  }
}
'

def overlay-switch [root: path]: nothing -> list<record> {
    if (missing $SESSION_TOOLS | is-not-empty) { return (tier-skip overlays $"needs ($SESSION_TOOLS | str join ', ')") }

    let shell = $root | path join shell
    shell-offscreen-build $TREE $shell
    for plugin in [appsearch clipboard] {
        assert ($shell | path join plugins $plugin | path exists) $"overlay-switch: the copy has no ($plugin) to import"
    }
    $OVERLAY_SWITCH | save --force ($shell | path join shell.qml)

    let run = session-run $root $WIDGETS_WAIT_MAX [quickshell --no-color -p $shell]
    let log = $run.stdout + $run.stderr
    let got = $log | lines | parse --regex '(?<step>OPENED|SWITCHED|CLOSED) (?<state>\{.*?\})'
        | each {|r| {$r.step: ($r.state | from json)} } | into record

    [
        (check "overlays: : hands the launcher over to the clipboard, the screen dimmed throughout" {
            OPENED: {launcher: true, clipboard: false, scrims: 1, progress: 1}
            SWITCHED: {launcher: false, clipboard: true, scrims: 1, progress: 1, dimmed: true}
            CLOSED: {launcher: false, clipboard: false, scrims: 0, progress: 0}
        } $got)
        (check "overlays: no QML error" [] (qml-errors ($log | split row "CLOSED" | first)))
    ]
}

# do not disturb, mine in a file from before dndOwn; an end I set passes while the screen is shared
const DND_HOLDS = 'import QtQuick
import Quickshell
import "plugins/notifications" as Notifications

ShellRoot {
  id: shell

  function note(step) { console.log("DND " + step + " " + JSON.stringify([service.doNotDisturb, service.dndSource, service.dndUntilMs > 0])) }

  Notifications.Service { id: service }

  SequentialAnimation {
    running: true
    // the saved state is read once the shell is up
    PauseAnimation { duration: 1500 }
    ScriptAction { script: {
      shell.note("loaded")
      service.dndHold("dndByFocus", true)
      service.dndHold("dndByFocus", false)
      shell.note("focus-ended")
      service.setDoNotDisturb(false)
      shell.note("switched-off")
      service.setDoNotDisturbUntil(Date.now() + 500)
      service.shareSync(true)
      shell.note("sharing")
    } }
    PauseAnimation { duration: 2000 }
    ScriptAction { script: {
      shell.note("end-passed")
      service.shareSync(false)
      shell.note("share-ended")
      Qt.quit()
    } }
  }
}
'

def dnd-holds [root: path]: nothing -> list<record> {
    if (missing $SESSION_TOOLS | is-not-empty) { return (tier-skip dnd $"needs ($SESSION_TOOLS | str join ', ')") }

    let shell = $root | path join shell
    shell-offscreen-build $TREE $shell
    $DND_HOLDS | save --force ($shell | path join shell.qml)
    let state = $root | path join state quickshell
    mkdir $state
    assert not ($state | path join notifications.json | path exists) "dnd-holds: the shell reads another case's settings"
    {dnd: true, dndByObs: false, dndByShare: false, dndUntilMs: 0} | to json | save ($state | path join notifications.json)

    let run = session-run $root $WIDGETS_WAIT_MAX [quickshell --no-color -p $shell]
    let log = $run.stdout + $run.stderr
    assert ($log != "") "dnd-holds: the shell said nothing at all"
    let got = $log | lines | parse --regex 'DND (?<step>\S+) (?<state>\[.*?\])' | each {|r| {$r.step: ($r.state | from json)} } | into record

    [
        (check "dnd: each hold ends only itself, the bar's switch all of them" {
            loaded: [true "" false]
            focus-ended: [true "" false]
            switched-off: [false "" false]
            sharing: [true "" true]
            end-passed: [true "screen share" false]
            share-ended: [false "" false]
        } $got)
        (check "dnd: no QML error" [] (qml-errors $log))
    ]
}

def media-run [root: path]: nothing -> list<record> {
    let tools = $SESSION_TOOLS ++ [python3 magick]

    if (missing $tools | is-not-empty) { return (tier-skip media $"needs ($tools | str join ', ')") }
    if (^python3 -I -c "import dbus.mainloop.glib, gi" | complete).exit_code != 0 { return (tier-skip media "needs python-dbus and python-gobject") }

    let driver = open --raw $MEDIA_DRIVER
    for group in $MEDIA_GROUPS {
        assert ($driver | str contains $"\ndef ($group)\(") $"media-run: media-driver.py has no ($group) scenarios"
    }
    $MEDIA_GROUPS | par-each {|group|
        let dir = $root | path join $group
        mkdir $dir

        hover-panel-stub | save ($dir | path join HoverPanel.qml)

        let run = session-run $dir $MEDIA_WAIT_MAX [python3 -I $MEDIA_DRIVER $TREE $dir $group]

        let log = $dir | path join quickshell.log
        let errors = if ($log | path exists) { qml-errors (open --raw $log) } else { [] }
        let failed = $run.stdout | lines | where $it =~ '^(FAIL|  expected|  actual)' | str trim
        let unexplained = if $run.exit_code != 0 and ($failed | is-empty) { [$run.stdout $run.stderr] } else { [] }

        let got = {exit: $run.exit_code, failed: ($failed ++ $unexplained ++ $errors)}
        check $"media: every ($group) scenario, no QML error" {exit: 0, failed: []} $got
    }
}

const HYPRLAND_SETS = [
    {}
    {
        monitors: [
            {output: DP-1, mode: "3840x2160@144", position: "0x0", scale: 1.666667}
            {output: HDMI-A-1, mode: preferred, position: "2304x0", scale: 1.0}
        ]
        main_monitor: DP-1
    }
]
const HYPRLAND_THEME = "nord"
const HYPRLAND_OK = "config ok"
const HYPRLAND_SKIPPED = "hyprland config: skipping"

def hyprland-run [root: path]: nothing -> list<record> {
    if (missing [Hyprland unshare] | is-not-empty) { return (tier-skip hyprland "needs Hyprland and unshare") }

    let home = $root | path join home
    let wal = $home | path join .cache wal
    mkdir $wal
    cp ($THEMES | path join $"($HYPRLAND_THEME).json") ($wal | path join colors.json)

    let base = [$"HOME=($home)" $"XDG_RUNTIME_DIR=($root)" $"PATH=($env.PATH | str join ':')" LANG=C.UTF-8]
    let render = (^env -i ...$base FORM_FACTOR=desktop $"DOTFILES=($REPO)" $"XDG_CACHE_HOME=($home | path join .cache)"
        timeout ($HYPRLAND_WAIT_MAX / 1sec | into string) nu --no-config-file -I $LIB $HYPRLAND_RENDER ($HYPRLAND_SETS | to nuon)) | complete

    let rendered = check "hyprland: config renders" {exit: 0, stderr: ""} {exit: $render.exit_code, stderr: ($render.stderr | str trim)}
    if $render.exit_code != 0 { return [$rendered] }

    let configs = glob ($home | path join * hyprland.lua)
    assert equal ($configs | length) ($HYPRLAND_SETS | length) "hyprland-run: a config per set of options"

    $HYPRLAND_SETS | enumerate | each {|set|
        let config = $home | path join ($set.index | into string) hyprland.lua

        let run = (^env -i ...$base timeout ($HYPRLAND_WAIT_MAX / 1sec | into string)
            unshare --user --map-current-user --net Hyprland --verify-config -c $config) | complete

        let log = $run.stdout + $run.stderr | ansi strip
        let verdict = $log | split row "Config parsing result:" | get --optional 1 | default "" | str trim

        let name = if ($set.item | is-empty) { "defaults" } else { $set.item | columns | str join "&" }
        check $"hyprland: ($name) verify" {exit: 0, verdict: $HYPRLAND_OK, skipped: []} {
            exit: $run.exit_code, verdict: $verdict, skipped: ($log | lines | where $it =~ $HYPRLAND_SKIPPED)
        }
    } | prepend $rendered
}

def toggles-tier [root: path]: nothing -> list<record> {
    if (missing [bwrap flock] | is-not-empty) { return (tier-skip toggles "needs bwrap and flock") }
    let rows = toggles-run $root
    assert ($rows | is-not-empty) "toggles-tier: no scenario ran"
    $rows
}

def main [] {
    let tiers = [
        [name run];
        [static {|dir| static-checks }]
        [qml {|dir|
            let ready = (qml-test-available) and (missing [bash] | is-empty)
            if $ready { qml-units $dir } else { tier-skip qml "needs Qt 6's qmltestrunner and bash" }
        }]
        [units {|dir| units $dir }]
        [scripts {|dir| scripts-run $dir }]
        [widgets {|dir| widgets-load $dir }]
        [overlays {|dir| overlay-switch $dir }]
        [dnd {|dir| dnd-holds $dir }]
        [media {|dir| media-run $dir }]
        [toggles {|dir| toggles-tier $dir }]
        [hyprland {|dir| hyprland-run $dir }]
    ]
    assert equal ($tiers.name | uniq) $tiers.name "desktop.test: two tiers would share a scratch dir"

    let root = mktemp --directory --tmpdir dot-desktop-test-XXXXXX
    let start = date now
    let rows = try {
        $tiers | par-each {|t|
            let dir = $root | path join $t.name
            mkdir $dir

            try { do $t.run $dir } catch {|e| [(check $"($t.name): runs" null $e.msg)] }
        } | flatten
    } catch {|e|
        rm --recursive --force $root
        error make {msg: $"desktop.test: ($e.rendered)"}
    }

    let took = (date now) - $start
    rm --recursive --force $root
    assert ($rows | is-not-empty) "desktop.test: every tier was skipped, nothing was checked"
    checks-exit desktop.test $rows --took $took --budget $TEST_TIME_MAX
}
