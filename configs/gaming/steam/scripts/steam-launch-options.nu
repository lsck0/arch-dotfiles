#!/usr/bin/env -S nu --no-config-file
# per game, not on the client: preloading into it breaks the webhelper websocket, MANGOHUD=1 is vulkan-only

const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join scripts lib state.nu) [save-atomic xdg]

# ENABLE_VKBASALT turns on gaming/vkbasalt's layer, which is inert where it is not installed
export const LAUNCH_OPTIONS_DEFAULT = "ENABLE_VKBASALT=1 gamemoderun mangohud %command%"
# PNGTuber Plus is opengl under proton: only obs-gamecapture's gl preload is captured, and mangohud's shim bypasses it
const LAUNCH_OPTIONS_APPS = {"2596880": "gamemoderun obs-gamecapture %command%"}
# every value this script ever wrote, former defaults included: a game still holding one is ours to update
const LAUNCH_OPTIONS_OURS = [
    $LAUNCH_OPTIONS_DEFAULT "gamemoderun mangohud %command%" "gamemoderun mangohud obs-gamecapture %command%"
]
# Steam's tools (Proton, the runtimes, the redistributables) have app manifests too, but no launch options
const TOOL_INSTALLDIR = '^(Proton|SteamLinuxRuntime)|^Steamworks Shared$'
# gaming/steam's launch_options when not the default: every launch of this script fills it, steam-launch.nu's too
const WANTED_FILE = [steam launch-options]
# every wanted value a fill got into all logins: a game still holding an older one is ours after the option changed
const FILLED_FILE = [steam launch-options.filled]
const APPS_PATH = [UserLocalConfigStore Software Valve Steam apps]
const STEAM_PROCESSES = [steam steamwebhelper]
const BACKUP_SUFFIX = ".dotfiles-bak"
const TOKEN = '"(?<s>(?:[^"\\]|\\.)*)"|(?<b>[{}])'
const SELF = path self

export def steam-root []: nothing -> path {
    $env.STEAM_ROOT? | default ($nu.home-dir | path join .local share Steam)
}

# An object is a list of {k, v}, v a string or a nested object: keeps order and steam's duplicate keys.
def vdf-object [tokens: list, start: int]: nothing -> record {
    mut i = $start
    mut pairs = []

    while $i < ($tokens | length) and ($tokens | get $i | get b) != "}" {
        let key = $tokens | get $i | get s
        if ($tokens | get ($i + 1) | get b) == "{" {
            let nested = vdf-object $tokens ($i + 2)
            $pairs = $pairs | append {k: $key, v: $nested.pairs}
            $i = $nested.next + 1
        } else {
            $pairs = $pairs | append {k: $key, v: ($tokens | get ($i + 1) | get s)}
            $i = $i + 2
        }
    }

    {pairs: $pairs, next: $i}
}

def vdf-parse []: string -> list {
    let text = $in
    if ($text | str replace --all --regex $TOKEN "" | str trim) != "" { error make {msg: "not plain quoted vdf"} }
    (vdf-object ($text | parse --regex $TOKEN) 0).pairs
}

def vdf-dump [pairs: list, level: int = 0]: nothing -> string {
    let indent = "" | fill --character "\t" --width $level
    $pairs | each {|p|
        if ($p.v | describe) == string {
            $"($indent)\"($p.k)\" \"($p.v)\"\n"
        } else {
            $"($indent)\"($p.k)\"\n($indent){\n(vdf-dump $p.v ($level + 1))($indent)}\n"
        }
    } | str join
}

# Plain text as a quoted vdf value holds it: parsed values keep their escapes, so a plain one is escaped once.
def vdf-escape []: string -> string {
    str replace --all '\' '\\' | str replace --all '"' '\"'
}

# Steam's keys compare case-insensitively.
def vdf-get [pairs: list, key: string]: nothing -> any {
    $pairs | where ($it.k | str lowercase) == ($key | str lowercase) | get --optional 0.v
}

def vdf-update [pairs: list, path: list<string>, change: closure]: nothing -> list {
    if ($path | is-empty) { return (do $change $pairs) }
    let key = $path.0 | str lowercase

    $pairs | each {|p|
        if ($p.k | str lowercase) != $key or ($p.v | describe) == string { return $p }
        $p | update v (vdf-update $p.v ($path | skip 1) $change)
    }
}

export def wanted-file []: nothing -> path { xdg state ...$WANTED_FILE }

def filled-file []: nothing -> path { xdg state ...$FILLED_FILE }

def filled-load []: nothing -> list<string> {
    let file = filled-file
    if ($file | path exists) { open --raw $file | lines } else { [] }
}

def filled-add [value: string]: nothing -> nothing {
    let filled = filled-load
    if ($value | str trim) == "" or $value in $LAUNCH_OPTIONS_OURS or $value in $filled { return }
    mkdir (filled-file | path dirname)
    $filled | append $value | to text | save-atomic (filled-file)
}

def wanted-default []: nothing -> string {
    let file = wanted-file
    if ($file | path exists) { open --raw $file } else { $LAUNCH_OPTIONS_DEFAULT }
}

# Changes with this script, the wanted options, a new login or a newly installed game.
export def launch-options-fingerprint [wanted: string]: nothing -> string {
    let configs = glob (steam-root | path join userdata "*" config localconfig.vdf) | sort
    [(open --raw $SELF | hash sha256) $wanted ...$configs ...(appids-installed | sort)] | str join "\n" | hash sha256
}

def appids-installed []: nothing -> list<string> {
    let folders = steam-root | path join steamapps libraryfolders.vdf

    let libraries = try {
        # libraryfolders holds string keys (contentstatsid) besides the numbered libraries
        vdf-get (open --raw $folders | vdf-parse) libraryfolders | default []
            | where ($it.v | describe) != string | each { vdf-get $in.v path } | compact
    } catch {|e|
        # absent until Steam's first start, when its own library is the only one
        if ($folders | path exists) { print --stderr $"steam-launch-options: cannot read ($folders): ($e.msg)" }
        []
    }

    $libraries | prepend (steam-root) | each { glob ($in | path join steamapps "appmanifest_*.acf") } | flatten
        | each {|manifest| app-manifest-game $manifest } | compact | uniq
}

# The appid a manifest installs, null for one of Steam's tools.
def app-manifest-game [manifest: path]: nothing -> any {
    let state = try { vdf-get (open --raw $manifest | vdf-parse) AppState } catch {|e|
        print --stderr $"steam-launch-options: cannot read ($manifest): ($e.msg)"
        null
    }
    let id = $manifest | path basename | parse "appmanifest_{id}.acf" | get 0.id

    if $state == null or not ($id =~ '^\d+$') { return null }
    if ((vdf-get $state installdir | default "") =~ $TOOL_INSTALLDIR) { return null }
    $id
}

# A game's options are ours while empty, ours, filled before or the wanted default; one the player typed stays.
def apps-fill [installed: list<string>, default: string, filled: list<string>]: list -> list {
    each {|app|
        if $app.k not-in $installed or ($app.v | describe) == string { return $app }
        let existing = vdf-get $app.v LaunchOptions
        let wanted = $LAUNCH_OPTIONS_APPS | get --optional $app.k | default $default | vdf-escape
        let ours_all = $LAUNCH_OPTIONS_OURS ++ $filled | append $default | each { vdf-escape }
        let ours = $existing == null or ($existing | str trim) == "" or $existing in $ours_all

        if not $ours or $existing == $wanted { return $app }

        let options = if ($app.v | any { ($in.k | str lowercase) == "launchoptions" }) {
            $app.v | each { if ($in.k | str lowercase) == "launchoptions" { $in | update v $wanted } else { $in } }
        } else { $app.v | append {k: LaunchOptions, v: $wanted} }

        $app | update v $options
    }
}

def localconfig-process [file: path, installed: list<string>, default: string, filled: list<string>]: nothing -> bool {
    let config = try { open --raw $file | vdf-parse } catch {|e|
        print --stderr $"steam-launch-options: cannot read ($file): ($e.msg)"
        null
    }
    if $config == null { return false }

    let updated = vdf-update $config $APPS_PATH {|apps| $apps | apps-fill $installed $default $filled }

    if $updated == $config { return true }
    let backup = $file + $BACKUP_SUFFIX
    if not ($backup | path exists) { cp --preserve [mode timestamps] $file $backup }
    vdf-dump $updated | save-atomic $file
    print $"steam-launch-options: filled the launch options in ($file)"
    true
}

# Steam overwrites localconfig.vdf on exit, so a fill while it runs is lost.
export def steam-open []: nothing -> bool {
    let uid = ^id -u | str trim
    $STEAM_PROCESSES | any {|p| (do { ^pgrep -u $uid -x $p } | complete).exit_code == 0 }
}

def main []: nothing -> nothing {
    if (steam-open) {
        print --stderr "steam-launch-options: Steam is open, skipping (it overwrites localconfig.vdf on exit; close Steam and rerun)"
        return
    }

    let configs = glob (steam-root | path join userdata "*" config localconfig.vdf)
    let installed = appids-installed
    let default = wanted-default
    let filled = filled-load

    if ($configs | is-not-empty) and ($installed | is-not-empty) {
        if not ($configs | each { localconfig-process $in $installed $default $filled } | all { $in }) { exit 1 }
        filled-add $default
    }
}
