#!/usr/bin/env -S nu --no-config-file
# fills gaming/steam's launch options into each installed game, never the client (see steam-launch.nu)

use std/assert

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

export def steam-root []: nothing -> path { $env.STEAM_ROOT? | default ($nu.home-dir | path join .local share Steam) }

# An object is a list of {k, v}, v a string or a nested object: keeps order and steam's duplicate keys.
def vdf-object [tokens: list, start: int]: nothing -> record {
    assert ($start <= ($tokens | length)) $"vdf-object: starts at ($start) of ($tokens | length) tokens"
    mut i = $start
    mut pairs = []

    while $i < ($tokens | length) and ($tokens | get $i | get b) != "}" {
        if ($tokens | get $i | get b) == "{" { error make {msg: $"vdf: a block without a key at token ($i)"} }
        let key = $tokens | get $i | get s
        if $i + 1 >= ($tokens | length) or ($tokens | get ($i + 1) | get b) == "}" { error make {msg: $"vdf: ($key) has no value"} }
        if ($tokens | get ($i + 1) | get b) == "{" {
            let nested = vdf-object $tokens ($i + 2)
            if $nested.next >= ($tokens | length) { error make {msg: $"vdf: the block of ($key) is not closed"} }
            $pairs = $pairs | append {k: $key, v: $nested.pairs}
            $i = $nested.next + 1
        } else {
            $pairs = $pairs | append {k: $key, v: ($tokens | get ($i + 1) | get s)}
            $i += 2
        }
    }

    assert ($i <= ($tokens | length)) $"vdf-object: read past the end, to ($i)"
    {pairs: $pairs, next: $i}
}

def vdf-parse []: string -> list {
    let text = $in
    if ($text | str replace --all --regex $TOKEN "" | str trim) != "" { error make {msg: "not plain quoted vdf"} }
    let tokens = $text | parse --regex $TOKEN
    let root = vdf-object $tokens 0
    # writing back a part of the file would drop the rest
    if $root.next != ($tokens | length) { error make {msg: "vdf: a block closes that never opened"} }
    $root.pairs
}

def vdf-dump [pairs: list, level: int = 0]: nothing -> string {
    assert ($level >= 0) $"vdf-dump: level ($level)"
    let indent = "" | fill --character "\t" --width $level
    let text = $pairs | each {|p|
        if ($p.v | describe) == string {
            $"($indent)\"($p.k)\" \"($p.v)\"\n"
        } else {
            $"($indent)\"($p.k)\"\n($indent){\n(vdf-dump $p.v ($level + 1))($indent)}\n"
        }
    } | str join

    assert (($text == "") == ($pairs | is-empty)) "vdf-dump: the pairs wrote nothing"
    $text
}

# Plain text as a quoted vdf value holds it: parsed values keep their escapes, so a plain one is escaped once.
def vdf-escape []: string -> string {
    let plain = $in
    let escaped = $plain | str replace --all '\' '\\' | str replace --all '"' '\"'
    assert ($escaped !~ '(?<!\\)(\\\\)*"') $"vdf-escape: ($escaped) ends its value early"
    assert (($escaped | str length) >= ($plain | str length)) $"vdf-escape: ($plain) got shorter"
    $escaped
}

# Steam's keys compare case-insensitively.
def vdf-get [pairs: list, key: string]: nothing -> any {
    assert ($key != "") "vdf-get: no key"
    $pairs | where ($it.k | str lowercase) == ($key | str lowercase) | get --optional 0.v
}

def vdf-update [pairs: list, path: list<string>, change: closure]: nothing -> list {
    assert ($path | all { $in != "" }) $"vdf-update: an empty key in ($path)"
    if ($path | is-empty) { return (do $change $pairs) }
    let key = $path.0 | str lowercase

    let updated = $pairs | each {|p|
        if ($p.k | str lowercase) != $key or ($p.v | describe) == string { return $p }
        $p | update v (vdf-update $p.v ($path | skip 1) $change)
    }

    assert equal ($updated | each { $in.k }) ($pairs | each { $in.k }) "vdf-update: a key moved or got lost"
    $updated
}

export def wanted-file []: nothing -> path {
    assert ($WANTED_FILE != $FILLED_FILE) "wanted-file: the record of filled values would become the wanted one"
    xdg state ...$WANTED_FILE
}

def filled-file []: nothing -> path { xdg state ...$FILLED_FILE }

def filled-load []: nothing -> list<string> {
    let file = filled-file
    let filled = if ($file | path exists) { open --raw $file | lines } else { [] }
    assert equal ($filled | uniq) $filled "filled-load: a value is recorded twice, filled-add checks for it"
    $filled
}

def filled-add [value: string]: nothing -> nothing {
    let filled = filled-load
    if ($value | str trim) == "" or $value in $LAUNCH_OPTIONS_OURS or $value in $filled { return }
    mkdir (filled-file | path dirname)
    $filled | append $value | to text | save-atomic (filled-file)
    assert equal (filled-load | last) $value "filled-add: the record does not read back"
    assert ($filled | all { $in in (filled-load) }) "filled-add: a former value got lost, its games would count as typed by hand"
}

# Changes with this script, the wanted options, a new login or a newly installed game.
export def launch-options-fingerprint [wanted: string]: nothing -> string {
    assert ($SELF | path exists) $"launch-options-fingerprint: no ($SELF)"
    assert equal ($LAUNCH_OPTIONS_OURS | uniq) $LAUNCH_OPTIONS_OURS "launch-options-fingerprint: a former default is listed twice"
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

    let ids = $libraries | prepend (steam-root) | each { glob ($in | path join steamapps "appmanifest_*.acf") } | flatten
        | each {|manifest| app-manifest-game $manifest } | compact | uniq

    assert equal ($ids | uniq) $ids "appids-installed: a game is listed twice"
    assert ($ids | all { $in =~ '^\d+$' }) $"appids-installed: no appid in ($ids)"
    $ids
}

# The appid a manifest installs, null for one of Steam's tools.
def app-manifest-game [manifest: path]: nothing -> any {
    assert (($manifest | path basename) =~ '^appmanifest_.*\.acf$') $"app-manifest-game: ($manifest)"
    assert ("A Proton Game" !~ $TOOL_INSTALLDIR) "app-manifest-game: a game with a tool's name in its own would be left out"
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
    let apps = $in
    assert ($LAUNCH_OPTIONS_DEFAULT in $LAUNCH_OPTIONS_OURS) "apps-fill: our own default would count as typed by hand"
    assert ($LAUNCH_OPTIONS_APPS | columns | all { $in =~ '^\d+$' }) "apps-fill: a key of LAUNCH_OPTIONS_APPS is no appid"
    assert ($LAUNCH_OPTIONS_APPS | values | all { str contains "%command%" }) "apps-fill: a game's options never start it"
    let filled_apps = $apps | each {|app|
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

    assert equal ($filled_apps | each { $in.k }) ($apps | each { $in.k }) "apps-fill: a game moved or got lost"
    $filled_apps
}

def localconfig-process [file: path, installed: list<string>, default: string, filled: list<string>]: nothing -> bool {
    assert equal ($file | path basename) localconfig.vdf $"localconfig-process: ($file)"
    assert ($BACKUP_SUFFIX != "") $"localconfig-process: ($file) would be its own backup"
    let config = try { open --raw $file | vdf-parse } catch {|e|
        print --stderr $"steam-launch-options: cannot read ($file): ($e.msg)"
        null
    }
    if $config == null { return false }

    let updated = vdf-update $config $APPS_PATH {|apps| $apps | apps-fill $installed $default $filled }

    if $updated == $config { return true }
    let text = vdf-dump $updated
    assert equal ($text | vdf-parse) $updated $"localconfig-process: what would be written to ($file) reads back differently"
    let backup = $file + $BACKUP_SUFFIX
    if not ($backup | path exists) { cp --preserve [mode timestamps] $file $backup }
    assert ($backup | path exists) $"localconfig-process: ($file) has no backup"
    $text | save-atomic $file
    assert equal (open --raw $file) $text $"localconfig-process: ($file) holds something else"
    print $"steam-launch-options: filled the launch options in ($file)"
    true
}

# Steam overwrites localconfig.vdf on exit, so a fill while it runs is lost.
export def steam-open []: nothing -> bool {
    let uid = ^id -u | str trim
    # pgrep -x compares with the comm, which the kernel cuts at 15 characters
    assert ($STEAM_PROCESSES | all { ($in | str length) <= 15 }) $"steam-open: a name of ($STEAM_PROCESSES) never matches"
    assert ($uid =~ '^\d+$') $"steam-open: ($uid) is no uid, another login's steam would count"
    $STEAM_PROCESSES | any {|p| (do { ^pgrep -u $uid -x $p } | complete).exit_code == 0 }
}

def main []: nothing -> nothing {
    if (steam-open) {
        print --stderr "steam-launch-options: Steam is open, skipping (it overwrites localconfig.vdf on exit; close Steam and rerun)"
        return
    }

    let configs = glob (steam-root | path join userdata "*" config localconfig.vdf)
    let installed = appids-installed
    let default = if (wanted-file | path exists) { open --raw (wanted-file) } else { $LAUNCH_OPTIONS_DEFAULT }
    if ($default | lines | length) > 1 { error make {msg: "steam-launch-options: the wanted launch options hold a line break"} }
    let filled = filled-load

    if ($configs | is-not-empty) and ($installed | is-not-empty) {
        if not ($configs | each { localconfig-process $in $installed $default $filled } | all { $in }) { exit 1 }
        filled-add $default
    }
}
