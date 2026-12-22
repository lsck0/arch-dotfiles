use module.nu *
use ../../base/nftables/mod.nu [devtools-guard]
use ../../core/wallust/scripts/editor.nu [editor-roles]
use ../../core/wallust/scripts/palette.nu [hex-to-rgb palette-rgb]

export const meta = {packages: {pacman: [godot npm rsync]}}

# bump with config/mcp/package.json's godot-mcp-server: the bridge and the addon speak one release's protocol
const URL = "https://github.com/tomyud1/godot-mcp.git"
const COMMIT = "2c1f30088437d9d842eb6b32069f93b979e718ec" # committed 2026-10-17
# the editor's GDScript LSP listens only while a project is open; the bridge's own port is no sign of the editor
const EDITOR_LSP = "127.0.0.1:6005"
# the bridge's websocket for the editor addon, fixed upstream
const BRIDGE_PORT = 6505
# map_project's visualizer takes the first free port from 6510 up; ten covers every session one desktop runs at once
const VISUALIZER_PORT_FIRST = 6510
const VISUALIZER_PORT_COUNT = 10
const EDITOR_SETTINGS_HEADER = "[gd_resource type=\"EditorSettings\" format=3]\n\n[resource]\n"
# icon_and_font_color names the icons' and text's colour (Auto, Dark, Light): a dark base takes Light
const ICON_AND_FONT_COLOR = {dark: 2, light: 1}
# the editor writes colours rounded so, which keeps its rewrite of the file equal to dot's
const COLOR_PRECISION = 3

export def link [cfg: record] {
    [
        (fetch-git $URL $COMMIT (xdg data godot-mcp))
        # the bridge and every dependency at the lock's hashes; none needs an install script
        (mcp-npm godot-mcp config/mcp (xdg data godot-mcp-server) --ignore-scripts)
        (link-commands scripts/godot-mcp-addon.nu)
        (mcp-command godot-mcp scripts/godot-mcp.nu --gate {probe: $EDITOR_LSP, app: "the Godot editor (a project open)"})
    ]
}

# whoever reaches the bridge drives the open editor, the visualizer edits scripts live: fw-devtools (base/nftables)
# keeps every uid but the owners off both
export def system [cfg: record] {
    let visualizer = 0..<$VISUALIZER_PORT_COUNT | each { $VISUALIZER_PORT_FIRST + $in }
    devtools-guard godot [$BRIDGE_PORT ...$visualizer]
}

# the editor keeps its settings per major.minor
def editor-settings []: nothing -> path {
    let version = package-version godot | split row "." | first 2 | str join "."
    xdg config godot $"editor_settings-($version).tres"
}

def editor-color [hex: string]: nothing -> string {
    let channels = $hex | hex-to-rgb | each { math round --precision $COLOR_PRECISION | into string }
    $"Color\(($channels | str join ', '), 1\)"
}

def editor-settings-has [file: path, settings: record]: nothing -> bool {
    if not ($file | path exists) { return false }
    let lines = open --raw $file | lines
    $settings | items {|key, value| $"($key) = ($value)" } | all {|line| $line in $lines }
}

# Sets each key where the file has it, appending the ones it lacks to its one [resource] section.
export def editor-settings-merge [file: path, settings: string]: nothing -> nothing {
    let raw = if ($file | path exists) { open --raw $file } else { $EDITOR_SETTINGS_HEADER }
    let text = $settings | from nuon | items {|key, value| {pattern: $"\(?m\)^($key) = .*$", line: $"($key) = ($value)"} }
        | reduce --fold $raw {|setting, text|
            if $text =~ $setting.pattern { $text | str replace --regex $setting.pattern $setting.line } else { $"($text)($setting.line)\n" }
        }
    mkdir ($file | path dirname)
    $text | save --force $file
}

# The editor's custom colour preset from the palette, its icons and text in the palette's mode; read when the editor
# starts. An editor left open writes its own values back on quit, and the next apply sets them again.
export def theme [cfg: record, wallpaper: string] {
    let p = palette-rgb godot
    if $p == null or not (command-exists godot) { return [] }

    let roles = $p | editor-roles $p.bg
    let settings = {
        interface/theme/color_preset: '"Custom"'
        interface/theme/base_color: (editor-color $roles.bg)
        interface/theme/accent_color: (editor-color $roles.info)
        interface/theme/icon_and_font_color: ($ICON_AND_FONT_COLOR | get (if $roles.light { "light" } else { "dark" }) | into string)
    }
    let file = editor-settings

    [(step editor-settings-merge $file ($settings | to nuon) --done=(editor-settings-has $file $settings))]
}
