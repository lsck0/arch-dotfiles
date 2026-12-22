#!/usr/bin/env -S nu --no-config-file
# Headless tiers side by side on scratch dirs, never the live session; a tier without its tools skips with a note.

use mod.nu [BAR_WIDGETS POMODORO_OPTIONS PREFS_OPTIONS options]
use test/qml-test.nu [qml-test-available qml-test-run session-run]
use test/qml-cases.nu *
use test/toggles-world.nu [toggles-run]
use checks.nu [check checks-exit stubs-save]
use config/plugins/bar/widgets/drives.nu [drives-from error-from]
use config/plugins/bar/widgets/timezone-offsets.nu [ZONES_DEFAULT]
use ../../base/tlp/mod.nu [UPOWER_LEVELS]
use config/plugins/bar/widgets/homelab-status.nu [auth-headers devices-from minecraft-from source-load]
use config/plugins/bar/widgets/devices-status.nu [devices-order status-from syncthing-from]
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
const MEDIA_GROUPS = [playback selection]
const WIDGETS_WAIT_MAX = 15sec
# a hang bound, not a budget: under lint's load on a laptop a clean render passes 30sec
const HYPRLAND_WAIT_MAX = 90sec

# A scenario that stops at its first broken step: one row, the step's message as what it got.
def attempt [case: string, body: closure]: nothing -> record {
    let got = try { do $body; null } catch {|e| $e.msg }
    check $case null $got
}

def fail [msg: string] { error make {msg: $msg} }

def missing [tools: list<string>]: nothing -> list<string> { $tools | where { which $in | is-empty } }

def tier-skip [tier: string, reason: string]: nothing -> list<record> {
    print --stderr $"desktop.test: warn: skipped the ($tier) tier, ($reason)"
    []
}

const NOT_WIDGETS = [BarSection HomelabDevices]
const UNBLURRED = [background notification-image-grab]
const QUOTE_KEYS = [text author cite source]
const QUOTE_CHARS_MAX = 300

def captures [text: string, pattern: string]: nothing -> list<string> {
    $text | parse --regex $pattern | get capture0 | uniq
}

def widget-names []: nothing -> list<string> {
    glob ($TREE | path join plugins bar widgets "*.qml") | each { path parse | get stem } | where $it not-in $NOT_WIDGETS | sort
}

def blur-missing []: nothing -> list<string> {
    let rules = open --raw ($HYPRLAND | path join config hyprland_windowrules.lua)
    let pattern = $rules | parse --regex 'name = "quickshell-blur",\s*match = \{\s*namespace = "(?<re>[^"]+)"' | get 0.re

    let qml = glob ($TREE | path join "**/*.qml")
    let cards = $qml | each { open --raw $in | parse --regex '(?m)^\s*name: "(?<n>[a-z-]+)"' | get n } | flatten
    let layers = $qml | each { open --raw $in | parse --regex 'WlrLayershell\.namespace: "quickshell-(?<n>[a-z-]+)"' | get n } | flatten

    $cards ++ $layers | uniq | where $it not-in $UNBLURRED and $it != "panel-" | where {|n| not ($"quickshell-($n)" =~ $pattern) }
}

def executable-problems [files: list<path>, what: string]: nothing -> list<string> {
    $files | each {|f|
        if not ($f | path exists) { $"($what) ($f) does not exist" } else if (^test -x $f | complete).exit_code != 0 {
            $"($what) ($f) is not executable"
        }
    } | compact
}

# quickshell's QML: target name to the text of the files declaring that IpcHandler.
def ipc-handlers []: nothing -> record {
    glob $"($TREE)/**/*.qml" | each {|file|
        let text = open --raw $file
        # a plain `target: "x"`, or Bar.qml's per-screen `ownsGlobalIpcTarget ? "bar" : ...`
        let targets = (captures $text 'target:\s*"([^"]+)"') ++ (captures $text 'ipcTarget:[^\n]*\?\s*"([^"]+)"')
        $targets | each {|target| {target: $target, text: $text} }
    } | flatten | reduce --fold {} {|it, acc| $acc | upsert $it.target (($acc | get --optional $it.target | default "") + $it.text) }
}

# Every target a bind in hyprland_keybindings.lua names: a renamed script or IPC function leaves a key that does nothing.
def keybinding-checks []: nothing -> list<record> {
    let lua = open --raw ($HYPRLAND | path join config hyprland_keybindings.lua)
    let scripts = captures $lua 'hypr_script\("([^"]+)"\)' | each { $HYPRLAND | path join scripts $in }
    let dotfiles = captures $lua '\$DOTFILES/([^ "'']+)' | where not ($it | str ends-with "/") | each { $REPO | path join $in }

    # scripts/mod.nu and the modules link <name>.nu or <name>.sh as ~/.local/bin/<name>; quickshell's as qs-<name>
    let sources = glob $"($REPO)/{scripts,configs}/**/*.{nu,sh}" --exclude [**/secrets/**] | path parse | get stem | uniq
    let shell_sources = glob $"($TREE)/scripts/*.{nu,sh}" | path parse | get stem
    let bins = captures $lua 'shell_bin\("([^"]+)"\)' | where {|name|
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

    [
        (check "keybinds: hypr_script and $DOTFILES scripts exist, executable" [] ((executable-problems $scripts hypr_script) ++ (executable-problems $dotfiles "$DOTFILES script")))
        (check "keybinds: every shell_bin has its source" [] $bins)
        (check "keybinds: quickshell calls parsed" true ($calls | is-not-empty))
        (check "keybinds: every quickshell call has its target and function" [] $broken_calls)
        (check "keybinds: bar panels parsed" true ($panels | is-not-empty))
        (check "keybinds: every bar panel has its widget" [] ($panels | where {|p| not ($qml =~ $"moduleName:\\s*\"($p)\"") }))
        (check "keybinds: every summoned plugin is in Plugins.js" [] ($summoned | where {|id| not ($plugins =~ $"\"($id)\"") }))
    ]
}

def quote-problems [file: string, quote: record]: nothing -> list<string> {
    [
        (if not ($WALLPAPERS | path join $file | path exists) { "no such wallpaper" })
        (if ($quote | columns | any { $in not-in $QUOTE_KEYS }) { $"keys other than ($QUOTE_KEYS | str join ', ')" })
        (if ($quote.text? | default "" | str length --grapheme-clusters) not-in 1..$QUOTE_CHARS_MAX { $"text not within 1..($QUOTE_CHARS_MAX) characters" })
        (if ($quote.author? | default "" | is-empty) { "no author" })
        (if ($quote.source? | default "") !~ '^https://' { "source is not an https URL" })
    ] | compact | each { $"($file): ($in)" }
}

# A flat `name: ({ key: value, ... })` object literal in a QML file, each value one JSON scalar.
def qml-object-read [file: path, name: string]: nothing -> record {
    open $file | parse --regex ('(?s)\b' + $name + ': \(\{(?<body>.*?)\}\)') | first | get body
        | lines | where not ($it | str trim | str starts-with "//") | str join " " | split row ","
        | where ($it | str trim | is-not-empty) | parse --regex '^\s*(?<key>\w+):\s*(?<value>.+?)\s*$'
        | reduce --fold {} {|row, out| $out | insert $row.key ($row.value | from json) }
}

# The defaults of the options behind `keys`, keyed like `keys`.
def option-defaults [keys: record]: nothing -> record { $keys | update cells {|option| $options | get $option | get default } }

# The fallbacks a missing generated json leaves are hand copies of the option defaults in mod.nu.
# Util.qml's battery low and critical percents
def battery-levels []: nothing -> record {
    let util = open --raw ($TREE | path join Commons/Util.qml)
    let level = {|name| $util | parse --regex ('property int battery' + $name + 'Percent: (?<value>\d+)') | get 0.value | into int }
    {low: (do $level Low), critical: (do $level Critical)}
}

# Theme.qml's fx knobs that are options (quickshell's theme-config), keyed by the knob, their fallback each
const THEME_FX_OPTIONS = {glowStrength: fx_glow, scanlineOpacity: fx_scanlines, matrixRain: fx_matrix_rain}

def theme-fx-fallbacks []: nothing -> record {
    open --raw ($TREE | path join Commons/Theme.qml) | parse --regex '"(?<key>\w+)": \["fx", (?<value>[-0-9.]+)'
        | where key in $THEME_FX_OPTIONS | reduce --fold {} {|row, out| $out | insert $row.key ($row.value | into float) }
}

def fallback-default-checks []: nothing -> list<record> {
    let prefs = qml-object-read ($TREE | path join Commons/Prefs.qml) defaults
    let pomodoro = qml-object-read ($TREE | path join Commons/TimerState.qml) pomoConfigDefault
    [
        # a string property holds no null: an unset path is "" there
        (check "Prefs.qml's defaults are the options' defaults" (option-defaults ($PREFS_OPTIONS | select ...($prefs | columns)) | update cells { default "" }) $prefs)
        (check "TimerState.qml's pomoConfigDefault is the pomodoro defaults" (option-defaults $POMODORO_OPTIONS) $pomodoro)
        (check "timezone-offsets.nu's ZONES_DEFAULT is clock_zones' default" $options.clock_zones.default $ZONES_DEFAULT)
        (check "Util.qml's battery levels are base/tlp's UPOWER_LEVELS" ($UPOWER_LEVELS | select low critical) (battery-levels))
        (check "Theme.qml's fx fallbacks are the fx options' defaults" (option-defaults $THEME_FX_OPTIONS | update cells { into float }) (theme-fx-fallbacks))
    ]
}

# A toggle of more states than off and on is a choice in the settings window, which runs its `set <state>`.
def toggle-set-missing []: nothing -> list<string> {
    glob ($REPO | path join scripts toggles toggle-*.nu) | where {|f|
        let text = open --raw $f
        ($text | str contains "--states") and not ($text =~ 'def (--wrapped )?"main set"')
    } | each { path basename } | sort
}

def static-checks []: nothing -> list<record> {
    let quotes = open ($WALLPAPERS | path join quotes.json) | items {|file, quote| quote-problems $file $quote } | flatten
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
    let parsed = if ($value | describe) != "string" { $value } else { try { $value | from nuon } catch { try { $value | from json } catch { $value } } }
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

        open --raw ($TREE | path join Commons Util.qml) | str replace --all --regex '(?m)^import Quickshell.*\n' '' | save ($module | path join Util.qml)
        "module utiltest\nsingleton Util 1.0 Util.qml\n" | save ($module | path join qmldir)
        cp ($TREE | path join Commons Palette.js) $module
        let themes = glob ($THEMES | path join "*.json") | sort | each {|f| {name: ($f | path parse | get stem), spec: (open $f)} }
        $".pragma library\nvar THEMES = ($themes | to json --raw);\n" | save ($module | path join Themes.js)
    }

    let failed = $run.output | lines | where $it =~ '^(FAIL!|\s+(Actual|Expected|Loc)\b)' | str trim
    let term = $run.output | lines | parse --regex 'qml: TERM (?<script>.*)$' | get --optional 0.script | default ""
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
    $DRIVE_NODE | merge {name: $name, path: $"/dev/($name)", type: $type, size: $GIB} | merge $fields
}

def volume [name: string, fstype: string, fields: record = {}]: nothing -> record {
    {
        path: $"/dev/($name)", name: $name, label: "", fstype: $fstype, sizeBytes: $GIB, mountpoint: "", usedBytes: null,
        fsSizeBytes: null, locked: false, readOnly: false
    } | merge $fields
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
        [unpartitioned [(node sdc disk {rm: true, fstype: exfat})] [{path: /dev/sdc, name: sdc, sizeBytes: $GIB, transport: "", canPowerOff: true, volumes: [(volume sdc exfat)]}]]
        [no-media [(node sdd disk {rm: true, size: 0})] []]
        [optical [(node sr0 rom {rm: true, fstype: iso9660, ro: true})] [{
            path: /dev/sr0, name: sr0, sizeBytes: $GIB, transport: "", canPowerOff: false
            volumes: [(volume sr0 iso9660 {readOnly: true})]
        }]]
    ]

    let errors = [
        [stderr want];
        ["Error unmounting /dev/sdb1: GDBus.Error:org.freedesktop.UDisks2.Error.DeviceBusy: Error unmounting /dev/sdb1: target is busy\n" "target is busy"]
        ["Error mounting /dev/sda1: GDBus.Error:org.freedesktop.UDisks2.Error.NotAuthorizedDismissed: Not authorized to perform operation" "Not authorized to perform operation"]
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
    $rows | each {|r| {metric: {server: $r.0}, value: ($r.1 | into float)} }
}

def phases [current: record]: nothing -> list<record> {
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
        [tick-without-dimensions ($running | merge {phase: (phases {vanilla: running}), dimensionTps: [], tickMean: (series [[vanilla 62.5]]), metricsUp: (series [[vanilla 1]])})
            [{name: vanilla, phase: running, players: 0, tps: 16.0, memUsedBytes: null, memLimitBytes: null, startFailures: 0}]]
        [tick-capped ($running | merge {dimensionTps: [], tickMean: (series [[atm 12]])}) [($atm | update tps 20) (do $asleep vanilla)]]
        [metrics-down ($running | merge {metricsUp: (series [[atm 0]])})
            [($atm | merge {tps: null, memUsedBytes: null, memLimitBytes: null}) (do $asleep vanilla)]]
        [start-failure ($MC_EMPTY | merge {phase: (phases {smeadcraft: starting}), startFailures: (series [[smeadcraft 0.4]])})
            [((do $asleep smeadcraft) | merge {phase: starting, startFailures: 1})]]
        [no-current-phase ($MC_EMPTY | merge {phase: [{metric: {server: atm, phase: running}, value: 0.0}]}) [((do $asleep atm) | update phase unknown)]]
    ] | each {|c| check $"minecraft: ($c.name)" $c.want (minecraft-from $c.series) }

    # the lab's read login (core/alloy's host:password copy): basic auth once it exists, no header before
    let login = $root | path join read-login
    let https = "https://prometheus.lab.test"
    let unauthed = auth-headers $login $https
    "pc:pass:word\n" | save $login
    let auth = [
        (check "homelab: no read login, no auth header" {} $unauthed)
        (check "homelab: read login as basic auth over https" {Authorization: $"Basic ("pc:pass:word" | encode base64)"} (auth-headers $login $https))
        (check "homelab: no read login over plain http" {} (auth-headers $login "http://10.9.0.100:9090"))
    ]

    $sources ++ $auth ++ [(check "homelab: onDemand of an always-on and an idle-window guest" [false true] (["10.9.0.7" "10.9.0.9"] | each {|ip| $by_ip | get $ip | get onDemand }))] ++ $minecraft
}

const PHONE = {id: "_phone_", name: "Galaxy S22", type: phone}
const NOTEBOOK = {id: "_notebook_", name: "luca-notebook", type: laptop}
const PHONE_PLUGINS = [kdeconnect_battery kdeconnect_findmyphone kdeconnect_ping kdeconnect_share kdeconnect_clipboard kdeconnect_sftp]

# which reachable device the phone widget shows, and its record from the D-Bus properties, gaps included
def phone-checks []: nothing -> list<record> {
    let full = status-from $PHONE $PHONE_PLUGINS {charge: 44, isCharging: true, hasBattery: true} {cellularNetworkStrength: 3, cellularNetworkType: "5G"} true
    let bare = status-from $PHONE [kdeconnect_ping] {} {cellularNetworkStrength: -1, cellularNetworkType: ""} false
    let empty = status-from $PHONE [] {hasBattery: false, charge: -1, isCharging: false} {} false

    [
        (check "devices: none" [] (devices-order []))
        (check "devices: phone first" [$PHONE $NOTEBOOK] (devices-order [$NOTEBOOK $PHONE]))
        (check "phone: full status" {battery: 44, charging: true, signal: 3, network: "5G", mounted: true, actions: {ring: true, ping: true, share: true, clipboard: true, browse: true}} ($full | select battery charging signal network mounted actions))
        (check "phone: bare status" {battery: null, charging: false, signal: null, actions: {ring: false, ping: true, share: false, clipboard: false, browse: false}} ($bare | select battery charging signal actions))
        (check "phone: no battery, no report" {battery: null, signal: null} ($empty | select battery signal))
    ] ++ (syncthing-checks) ++ (lab-device-checks)
}

def lab-device-checks []: nothing -> list<record> {
    let row = {|device, value| {metric: {device: $device}, value: $value} }
    let now = 10_000.0
    let series = {
        connected: [(do $row pc 1.0) (do $row phone 0.0)]
        lastSeen: [(do $row pc $now) (do $row phone ($now - 7200))]
        handshake: [(do $row phone ($now - 120))]
        completion: [(do $row pc 1.0) (do $row phone 0.425)]
        need: [(do $row phone 2048.0)]
    }
    let rows = devices-from [pc phone ipad] $series $now

    [
        (check "lab devices: online and complete" {name: pc, connected: true, seenMin: 0, handshakeMin: null, completionPct: 100, needBytes: 0} $rows.0)
        (check "lab devices: away, behind, over the vpn" {connected: false, seenMin: 120, handshakeMin: 2, completionPct: 42, needBytes: 2048} ($rows.1 | reject name))
        (check "lab devices: never seen" {connected: false, seenMin: null, handshakeMin: null, completionPct: null} ($rows.2 | select connected seenMin handshakeMin completionPct))
    ]
}

def syncthing-checks []: nothing -> list<record> {
    let own = "AAAAAAA-1"
    let nas = "BBBBBBB-2"
    let laptop = "CCCCCCC-3"
    let config = {
        devices: [{deviceID: $own, name: pc, paused: false} {deviceID: $nas, name: nas, paused: false} {deviceID: $laptop, name: notebook, paused: true}]
    }
    let connections = {$nas: {connected: true, paused: false, address: "10.0.0.1:22000", isLocal: true, startedAt: "t", inBytesTotal: 5, outBytesTotal: 6}}
    let status = syncthing-from $connections $config $own

    [
        (check "syncthing: own device left out" [BBBBBBB CCCCCCC] $status.devices.id)
        (check "syncthing: connected peer" {connected: true, local: true, since: "t", in: 5} ($status.devices.0 | select connected local since in))
        (check "syncthing: unseen peer" {connected: false, paused: true, since: "", in: 0} ($status.devices.1 | select connected paused since in))
    ]
}

const NOW = 1_800_000_000
const BERLIN = {lat: 52.52, lon: 13.40}
const BERLIN_COORDS = "52.52,13.40"
const VIENNA = {lat: 48.20, lon: 16.37}
const LISBON = {lat: 38.72, lon: -9.14}

def query [url: string]: nothing -> record { $url | url parse | get params | transpose -dr }

def reply [alerts: list]: nothing -> record { {ok: true, supported: true, alerts: $alerts, countryOthers: 0} }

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
        check $"weather: area tokens of ($texts | to nuon)" {empty: [], bayern: (do $named Bayern [bayern]), kreis: (do $named "Kreis Ansbach" [ansbach])} {
            empty: ($map | get -o ""), bayern: (if "Bayern" in $texts { $map | get -o Bayern }), kreis: (if "Kreis Ansbach" in $texts { $map | get -o "Kreis Ansbach" })
        }
    }

    let half = 512 * 156543.03392 / 128 / 2 | into string --decimals 6
    let plan = base-plan $BERLIN.lat $BERLIN.lon
    let frame = query (radar-plan-dwd $BERLIN.lat $BERLIN.lon | first | get url)
    let lisbon = base-plan $LISBON.lat $LISBON.lon
    let aligned = [relief lines] | each {|part| query ($plan | get $part) | select bbox srs width height } | uniq

    $alerts ++ $tokens ++ [
        (check "weather: windy threshold per unit" [39.0 24.2 39.0] (["km/h" "mp/h" null] | each { windy-threshold $in }))
        (check "weather: same cell served" $place ($place | place-current (place-key 52.51 13.41)))
        (check "weather: other cell, keyless, no place: a miss" [null null null] [($place | place-current (place-key $VIENNA.lat $VIENNA.lon)) ({address: {country_code: de}} | place-current $berlin) (null | place-current $berlin)])
        (check "weather: place key is a hash" true ($berlin =~ '^[0-9a-f]{64}$'))
        (check "weather: same place reply served" $cached ($cached | reply-current $berlin))
        (check "weather: other place, keyless, no reply: a miss" [null null null] [($cached | reply-current (place-key $VIENNA.lat $VIENNA.lon)) (reply [] | reply-current $berlin) (null | reply-current $berlin)])
        (check "weather: bbox at null island" $"-($half),-($half),($half),($half)" (radar-bbox 0.0 0.0))
        (check "weather: base layers share the radar frame" [($frame | select bbox srs width height)] $aligned)
        (check "weather: base transparency" ["false" "true"] [(query $plan.relief).transparent (query $plan.lines).transparent])
        (check "weather: bundeslaender in dwd range" "dwd:Warngebiete_Bundeslaender,dwd:Laender" (query $plan.lines).layers)
        (check "weather: extent key per place" [true false] [($plan.extent == (radar-extent $BERLIN.lat $BERLIN.lon)) ($plan.extent == (radar-extent 52.53 13.40))])
        (check "weather: attribution in dwd range" true ("GeoBasis-DE / BKG" in $plan.attribution))
        (check "weather: no bundeslaender outside dwd range" ["dwd:Laender" false] [(query $lisbon.lines).layers ("GeoBasis-DE / BKG" in $lisbon.attribution)])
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

    if not (base-ink $relief $lines $mask) { fail "ink failed" }

    let alpha = [20 60 100 140] | each {|x| ^magick $mask -format $"%[fx:p{($x),20}.a]" info: | into float }
    let colour = ^magick $mask -format "%[channels] %[fx:minima.r]" info:

    if ($alpha.0 - 0.3 | math abs) > 0.02 or $alpha.1 > 0.1 or $alpha.2 <= $alpha.1 or ($alpha.3 - 0.7 | math abs) > 0.02 {
        fail $"ink levels: ($alpha)"
    }

    if not ($colour starts-with "graya") or not ($colour ends-with " 1") { fail $"ink is not white: ($colour)" }

    let file = $dir | path join base.png
    ^magick -size 1x1 xc:white $file
    let base = {ok: true, file: $file, extent: $plan.extent, recipe: $plan.recipe, attribution: $plan.attribution}

    if ($base | base-current $plan) != $base { fail "same extent base missed" }
    if ($base | base-current $lisbon) != null { fail "other extent base served" }
    if ($base | upsert recipe x | base-current $plan) != null { fail "other recipe base served" }
    if ($base | upsert file ($dir | path join gone.png) | base-current $plan) != null { fail "base without mask served" }
    if ($base | upsert ok false | base-current $plan) != null or (null | base-current $plan) != null { fail "no base served" }

    mkdir ($dir | path join quickshell radar)
    let manifest = $dir | path join quickshell radar base.json
    $base | to json -r | save $manifest
    ^touch -d "-400 days" $manifest
    let before = ls -l $manifest | get 0.modified

    let got = with-env {XDG_CACHE_HOME: $dir} { base-for $BERLIN.lat $BERLIN.lon }
    if $got != $base or (ls -l $manifest | get 0.modified) != $before { fail $"base cache hit: ($got | to nuon)" }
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

    if ($got.alerts | get -o endsAt) != [($now + 60)] { fail $"cache hit: ($got | to nuon)" }
}

def units [root: path]: nothing -> list<record> {
    let weather = if (missing [magick] | is-empty) { weather-checks $root } else { tier-skip "weather" "needs magick" }
    (drive-checks) ++ (homelab-checks $root) ++ (phone-checks) ++ $weather
}

const ART_BLUE = "#2050E0"

def art-accent-checks [dir: path]: nothing -> list<record> {
    mkdir $dir
    let cache = $dir | path join cache

    let accent = {|file|
        let run = ^nu --no-config-file $ART_ACCENT --cache-dir $cache $file | complete
        if $run.exit_code != 0 { $"exit ($run.exit_code): ($run.stderr)" } else { $run.stdout }
    }

    let image = {|name, args| let f = $dir | path join $name; ^magick ...$args $f; $f }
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

    "#123456" | save --force ($cache | path join (open --raw $red | hash md5))
    $rows ++ [(check "art accent: cached per content" "#123456" (do $accent $red))]
}

const CAPTURE_STUBS = [notify-send quickshell systemctl systemd-run]

def stubs-logging [bin: path, names: list<string>, log: string]: nothing -> nothing {
    stubs-save $bin ($names | each {|name| {$name: $"echo \"($name) $*\" >> ($log)"} } | into record) --shebang "#!/bin/sh"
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
        let exits = $cases | each {|c| (^nu --no-config-file $CAPTURE task ...$c.words | complete).exit_code }
        let stored = ^task rc.verbose=nothing rc.json.array=on export | from json | get description
        let note = ^nu --no-config-file $CAPTURE note try --dry-run first | complete
        let inbox = $root | path join home sync notes inbox.md
        let bad = ^nu --no-config-file $CAPTURE task due:notadate thing | complete

        [
            (check "capture: every task stored" ($cases | each { 0 }) $exits)
            (check "capture: words as typed" ($cases | get want) $stored)
            (check "capture: note as typed" [0 true] [$note.exit_code (($inbox | path exists) and (open --raw $inbox | str contains "try --dry-run first"))])
            (check "capture: a failed task notified with its line" [true true] [($bad.exit_code != 0) (open --raw $log | str contains "+ due:notadate thing")])
        ]
    }
}

const SCREENSHOT_LOGGERS = [busctl uwsm-app satty]
# hyprctl answers for one focused output, grim writes a one-byte image to its last argument, the toast prints its id
# and then the button $TOAST_ANSWER names
# its freeze, a hyprpicker that runs until killed; grim notes whether that freeze still held when it read the screen
const SCREENSHOT_FREEZE = "sleep 31.7"
const SCREENSHOT_STUBS = {
    hyprctl: r#'case "$*" in
  *layers*) echo '{"DP-1": {"levels": {"3": [{"namespace": "hyprpicker"}]}}}' ;;
  *) echo '[{"name": "DP-1", "focused": true}]' ;;
esac'#
    hyprpicker: $"touch \"$XDG_RUNTIME_DIR/.hyprpicker_test\"; exec ($SCREENSHOT_FREEZE)"
    slurp: 'echo "0,0 10x10"'
    grim: 'pgrep -f "$FREEZE" > /dev/null && echo "grim frozen $*" >> "$LOG"; for last; do :; done; printf x > "$last"'
    wl-copy: 'cat > /dev/null; echo "wl-copy $*" >> "$LOG"'
    notify-send: 'echo "notify-send $*" >> "$LOG"; printf "42\n%s\n" "$TOAST_ANSWER"'
}

# screenshot.nu closes the toast before it before capturing, shows its own with the thumbnail and buttons, and runs the
# button pressed; its toast file goes with its toast
def screenshot-checks [root: path]: nothing -> list<record> {
    let bin = $root | path join bin
    let log = $root | path join calls.log
    let run = $root | path join run
    let home = $root | path join home
    mkdir $run $home
    stubs-logging $bin $SCREENSHOT_LOGGERS $log
    stubs-save $bin $SCREENSHOT_STUBS --shebang "#!/bin/sh"
    "7 1" | save ($run | path join screenshot-toast)

    let env_test = {
        PATH: ([$bin] ++ $env.PATH), HOME: $home, XDG_RUNTIME_DIR: $run, LOG: $log, FREEZE: $SCREENSHOT_FREEZE
        XDG_CACHE_HOME: ($home | path join .cache)
    }

    with-env ($env_test | insert TOAST_ANSWER edit) {
        let r = ^nu --no-config-file $SCREENSHOT output | complete
        let calls = open --raw $log | lines
        let shot = ls ($home | path join pictures screenshots) | get 0?.name | default ""
        let toast = $calls | where $it starts-with "notify-send" | get 0? | default ""

        [
            (check "screenshot: saved and copied" [0 true true] [$r.exit_code ($shot != "") ("wl-copy --type image/png" in $calls)])
            (check "screenshot: the toast before closed" true ($calls | any { $in ends-with "CloseNotification u 7" }))
            (check "screenshot: toast with thumbnail, buttons and a click that opens" [true true true true] [
                ($toast | str contains $"string:image-path:($shot)") ($toast | str contains "--action=edit=Edit")
                ($toast | str contains "--action=open=Open") ($toast | str contains "lsck0-exec-argv:[\"xdg-open\"")
            ])
            (check "screenshot: Edit opens the editor on the file" true
                ($"uwsm-app -- satty --filename ($shot) --output-filename ($shot)" in $calls))
            (check "screenshot: toast file gone with its toast" false ($run | path join screenshot-toast | path exists))
        ]
    } | append (with-env ($env_test | insert TOAST_ANSWER "") {
        let r = ^nu --no-config-file $SCREENSHOT region | complete
        let frozen = open --raw $log | lines | where $it starts-with "grim frozen -g 0,0 10x10"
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
    if ($env.FAIL_RUN? | default "") == "1" { print -e "Failed to start transient timer unit"; exit 1 }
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

def reminder [...args: string]: nothing -> record { ^nu --no-config-file $REMINDER ...$args | complete }

def calls [root: path]: nothing -> string { open --raw ($root | path join fake calls.log) }

def calls-reset [root: path]: nothing -> nothing { "" | save -f ($root | path join fake calls.log) }

def pending [root: path]: nothing -> table { open ($root | path join run quickshell-reminders.json) | get reminders }

def records [root: path]: nothing -> list<string> {
    glob ($root | path join state quickshell reminders *.json) | each { path parse | get stem }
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
        let r = reminder 5 tea
        if $r.exit_code != 0 { fail $"set: ($r.stderr)" }
        let armed = calls $root
        if not ($armed =~ '--on-calendar=\d{4}-\d\d-\d\d \d\d:\d\d:\d\d UTC --timer-property=AccuracySec=1s') { fail $"not wall-clock: ($armed)" }
        if ($armed | str contains "--on-active") { fail "monotonic timer armed" }

        if (reminder 1 "--" "--call mom").exit_code != 0 { fail "a message starting with -- not set" }
        if (reminder at (((date now | into int) // 1_000_000_000) + 7200 | into string)).exit_code != 0 { fail "at not set" }
        if (reminder at "5").exit_code == 0 { fail "a past at was set" }
        let labels = pending $root | get label | sort
        if ($labels | length) != 3 or $labels.0 != "--call mom" or not ($labels.1 starts-with "reminder at ") or $labels.2 != "tea" {
            fail $"labels ($labels | to nuon)"
        }
        if (records $root | length) != 3 { fail "records not kept" }

        let tea = pending $root | where label == tea | first | get unit
        if (reminder rename $tea "--" "-5 degrees").exit_code != 0 { fail "rename" }
        if (reminder cancel quickshell-reminder-1m-0).exit_code == 0 { fail "cancel of a missing reminder succeeded" }
        let call = pending $root | where label == "--call mom" | first | get unit
        if (reminder cancel $call).exit_code != 0 or $call in (records $root) { fail "cancel left its record" }

        # a message starting with - reaches the alert card whole
        if (reminder 4 "--" "--call dad").exit_code != 0 { fail "a second message starting with -- not set" }
        let dad = pending $root | where label == "--call dad" | first | get unit
        calls-reset $root
        let r = reminder _fire $dad
        if $r.exit_code != 0 or not (calls $root | str contains '"title":"--call dad"') or not (calls $root | str contains '"message":"--call dad"') {
            fail $"fire of a -- message: ($r.stderr) (calls $root)"
        }
        if $dad in (records $root) { fail "fire left its record" }

        # a lone true, false or null word is a name, not a bool or null
        if (reminder 2 "--" "true").exit_code != 0 { fail "a message true not set" }
        let word = pending $root | where label == "true" | get --optional 0.unit
        if $word == null { fail "message true lost" }
        if (reminder rename $word "--" "null").exit_code != 0 { fail "rename to null" }
        if "null" not-in (pending $root | get label) { fail "rename to null lost" }
        if (reminder cancel $word).exit_code != 0 { fail "cancel of the true reminder" }

        # a word such as --x=(cmd) after -- is the name, never evaluated as nu code
        if (reminder 2 "--" "--x=(1 + 1)").exit_code != 0 { fail "a message --x=(1 + 1) not set" }
        let code = pending $root | where label == "--x=(1 + 1)" | get --optional 0.unit
        if $code == null { fail $"message --x=\(1 + 1\) evaluated: (pending $root | get label | to nuon)" }
        if (reminder rename $code "--" "--y=(2 + 2)").exit_code != 0 or "--y=(2 + 2)" not-in (pending $root | get label) { fail "rename to --y=(2 + 2)" }
        if (reminder cancel $code).exit_code != 0 { fail "cancel of the --x reminder" }

        # a reboot takes the timers and the runtime index; one record has passed while the machine was off
        rm -rf ($root | path join fake units) ($root | path join run quickshell-reminders.json)
        let missed = "quickshell-reminder-7m-1"
        {unit: $missed, at: 1700000000, message: "laundry"} | to json -r | save ($root | path join state quickshell reminders $"($missed).json")
        calls-reset $root
        if (reminder rearm).exit_code != 0 { fail "rearm" }
        let labels = pending $root | get label | sort
        if ($labels | length) != 3 or "-5 degrees" not-in $labels or "laundry" not-in $labels { fail $"rearmed ($labels | to nuon)" }
        calls-reset $root
        reminder rearm | ignore
        if (calls $root | str contains "systemd-run") { fail "rearm re-armed a running timer" }

        calls-reset $root
        reminder _fire $missed | ignore
        if not (calls $root | str contains '"body":"missed at ') or $missed in (records $root) { fail $"missed fire: (calls $root)" }
        if not (calls $root | str contains "notify-send -a alert -u critical") { fail "fallback not a kept critical alert" }

        let before = records $root
        let r = with-env {FAIL_RUN: "1"} { reminder 3 pizza }
        if $r.exit_code == 0 or (records $root) != $before or not (calls $root | str contains "Reminder not set") { fail "failed arm not reported" }

        let clock = (date now) + 2hr | format date '%H:%M'
        let r = ^nu --no-config-file $CAPTURE remind $clock dentist | complete
        if $r.exit_code != 0 or "dentist" not-in (pending $root | get label) { fail $"capture remind ($clock): ($r.stderr)" }
        let r = ^nu --no-config-file $CAPTURE remind 10min tea | complete
        if $r.exit_code != 0 { fail $"capture remind 10min: ($r.stderr)" }
    }
}

const OBS_CONNECTS = 20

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
    let got = with-env {XDG_CONFIG_HOME: $root, OBS_PORT: $port, OBS_CONNECTS: $OBS_CONNECTS} { ^nu --no-config-file -c $probe | complete }
    let counts = try { $got.stdout | from json } catch { $got.stderr | str trim }
    [(check $"obs: ($OBS_CONNECTS) connects to a closed port spawn nothing and leak no thread" {sockets: 0, threads: 0} $counts)]
}

def scripts-run [root: path]: nothing -> list<record> {
    let art = if (missing [magick] | is-empty) { art-accent-checks ($root | path join art) } else { tier-skip "art accent" "needs magick" }
    let capture = if (missing [task] | is-empty) { capture-checks ($root | path join capture) } else { tier-skip "capture" "needs task" }
    $art ++ $capture ++ (screenshot-checks ($root | path join screenshot)) ++ (obs-checks ($root | path join obs)) ++ [(attempt "reminder: set, rename, cancel, fire, rearm" {|| reminder-scenario ($root | path join reminder) })]
}

# QML trouble in a quickshell log: a type that failed, a binding that threw or could not land
const QML_ERROR = '\bERROR\b|TypeError|ReferenceError|is not a type|Unable to assign|non-existent property|unavailable'
# environment, not the shell: no pipewire offline
const QML_ERROR_EXPECTED = 'pipewire context'
# PrivacyIndicator binds Pipewire's nodes: without a pipewire context its subtypes fail to build (the live bar has one)
const QML_ERROR_NO_PIPEWIRE = 'indicators/(Camera|Microphone|ScreenShare)\.qml\[\d+:\d+\]: PrivacyIndicator is not a type'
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

    ["import QtQuick" "" "Item {" "  visible: false" "  default property alias body: inner.data" "  Item { id: inner }" ...$props ...$signals ...$functions "}" ""]
    | str join "\n"
}

# every bar widget in one offscreen shell copy, quitting once all are made
def widgets-load [root: path]: nothing -> list<record> {
    if (missing $SESSION_TOOLS | is-not-empty) { return (tier-skip widgets $"needs ($SESSION_TOOLS | str join ', ')") }

    let shell = $root | path join shell
    ^cp --recursive $TREE $shell
    hover-panel-stub | save --force ($shell | path join Ui HoverPanel.qml)

    let widgets = widget-names

    [
        "import QtQuick" "import Quickshell" "import \"plugins/bar/widgets\"" "" "ShellRoot {" "  Item {"
        ...($widgets | each { $"    ($in) {}" })
        "  }" "  Component.onCompleted: {" "    console.log(\"WIDGETS LOADED\")" "    Qt.callLater(() => { console.log(\"WIDGETS QUIT\"); Qt.quit() })" "  }" "}" ""
    ] | str join "\n" | save --force ($shell | path join shell.qml)

    let run = session-run $root $WIDGETS_WAIT_MAX [quickshell --no-color -p $shell]
    # the teardown after the quit unbinds what it destroys: only the lines before it count
    let log = $run.stdout + $run.stderr | split row "WIDGETS QUIT" | first

    [
        (check $"widgets: all ($widgets | length) made, then quit" {made: true, exit: 0} {made: ($log | str contains "WIDGETS LOADED"), exit: $run.exit_code})
        (check "widgets: no QML error" [] (qml-errors $log))
    ]
}

def media-run [root: path]: nothing -> list<record> {
    let tools = $SESSION_TOOLS ++ [python3 magick]

    if (missing $tools | is-not-empty) { return (tier-skip media $"needs ($tools | str join ', ')") }
    if (^python3 -I -c "import dbus.mainloop.glib, gi" | complete).exit_code != 0 { return (tier-skip media "needs python-dbus and python-gobject") }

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

    $HYPRLAND_SETS | enumerate | each {|set|
        let config = $home | path join ($set.index | into string) hyprland.lua

        let run = (^env -i ...$base timeout ($HYPRLAND_WAIT_MAX / 1sec | into string)
            unshare --user --map-current-user --net Hyprland --verify-config -c $config) | complete

        let log = $run.stdout + $run.stderr | ansi strip
        let verdict = $log | split row "Config parsing result:" | get --optional 1 | default "" | str trim

        check $"hyprland: (if ($set.item | is-empty) { "defaults" } else { $set.item | columns | str join "&" }) verify" {exit: 0, verdict: $HYPRLAND_OK, skipped: []} {
            exit: $run.exit_code, verdict: $verdict, skipped: ($log | lines | where $it =~ $HYPRLAND_SKIPPED)
        }
    } | prepend $rendered
}

def toggles-tier [root: path]: nothing -> list<record> {
    if (missing [bwrap flock] | is-not-empty) { return (tier-skip toggles "needs bwrap and flock") }
    toggles-run $root
}

def main [] {
    let root = mktemp --directory --tmpdir dot-desktop-test-XXXXXX

    let tiers = [
        [name run];
        [static {|dir| static-checks }]
        [qml {|dir| if (qml-test-available) and (missing [bash] | is-empty) { qml-units $dir } else { tier-skip qml "needs Qt 6's qmltestrunner and bash" } }]
        [units {|dir| units $dir }]
        [scripts {|dir| scripts-run $dir }]
        [widgets {|dir| widgets-load $dir }]
        [media {|dir| media-run $dir }]
        [toggles {|dir| toggles-tier $dir }]
        [hyprland {|dir| hyprland-run $dir }]
    ]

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
    checks-exit desktop.test $rows --took $took --budget $TEST_TIME_MAX
}
