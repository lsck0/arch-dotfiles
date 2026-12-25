#!/usr/bin/env -S nu --no-config-file

use std/assert

# spotify_player hardcodes ~/.cache, ignoring XDG_CACHE_HOME
const SPOTIFY_DIR = ".cache/spotify-player"
const SPOTIFY_KEEP = 3
const SPOTIFY_EXTENSIONS = [log backtrace]
const LOG_AGE_MAX = 14day
const LOG_EXTENSIONS = [log backtrace txt]
# fluxer's module updater keeps every renderer bundle it downloaded; state.json names the ones still in play
const FLUXER_MODULES = ".config/fluxer/modules"
const FLUXER_PROCESS = "^/opt/fluxer-bin/fluxer"
const FLUXER_BUNDLE_HASH = '(?<hash>[0-9a-f]{64})'
const APP_LOGS = [
    [dir process];
    [.xlcore/logs XIVLauncher]
    [.local/share/ModrinthApp/launcher_logs ModrinthApp]
    [.local/state/Heroic/logs heroic]
]

def app-running [pattern: string]: nothing -> bool {
    assert ($pattern != "") "app-running: an empty pattern matches every process"
    (^pgrep -f -- $pattern | complete).exit_code == 0
}

def logs-in [dir: path, extensions: list<string>]: nothing -> table {
    assert (not ($dir | str starts-with "/")) $"logs-in: ($dir) is not under the home"
    assert (".." not-in ($dir | path split)) $"logs-in: ($dir) leaves the home"
    assert ("" not-in $extensions) $"logs-in: every file without an extension in ($dir) would count as a log"
    let dir = $nu.home-dir | path join $dir
    if not ($dir | path exists) { return [] }
    ls --all $dir | where type == file and ($it.name | path parse | get extension) in $extensions
}

# The downloaded bundles no committed, previous, staged, rejected or floor entry of state.json names.
def fluxer-bundles-stale []: nothing -> list<path> {
    let dir = $nu.home-dir | path join $FLUXER_MODULES
    let state = $dir | path join state.json
    if not ($state | path exists) { return [] }

    # shell_ranges keys every bundle ever seen, so it names nothing about what is in play
    let named = open $state | reject --optional shell_ranges | to json --raw
        | parse --regex $FLUXER_BUNDLE_HASH | get hash
    # none at all is a state file in a new form, not a set of bundles nobody needs
    if ($named | is-empty) {
        print --stderr $"home-sweep: ($state) names no bundle, none removed"
        return []
    }
    assert (($FLUXER_MODULES | path split | length) > 1) $"fluxer-bundles-stale: ($FLUXER_MODULES) is a whole top dir of the home"
    glob ($dir | path join download "*.br") | where ($it | path parse | get stem) not-in $named
}

def main []: nothing -> nothing {
    assert ($SPOTIFY_KEEP >= 1) "home-sweep: the newest log, the one a crash is read from, would go"
    assert ($LOG_AGE_MAX >= 1day) $"home-sweep: ($LOG_AGE_MAX) removes logs of the running day"
    assert equal ($APP_LOGS.dir | uniq) $APP_LOGS.dir "home-sweep: a dir listed twice, one row's running app would not protect it"

    if not (app-running spotify_player) {
        for ext in $SPOTIFY_EXTENSIONS {
            logs-in $SPOTIFY_DIR [$ext] | sort-by modified --reverse | skip $SPOTIFY_KEEP
            | each { rm $in.name } | ignore
        }
    }

    if not (app-running $FLUXER_PROCESS) { fluxer-bundles-stale | each { rm $in } | ignore }

    for app in ($APP_LOGS | where not (app-running $it.process)) {
        logs-in $app.dir $LOG_EXTENSIONS | where modified < ((date now) - $LOG_AGE_MAX) | each { rm $in.name } | ignore
    }

    # uv's cache is content-addressed and hardlinked into venvs, so only uv itself may trim it: prune drops the
    # entries nothing current names, taking uv's cache lock first
    if (which uv | is-not-empty) {
        let pruned = ^uv cache prune --quiet | complete
        if $pruned.exit_code != 0 { print --stderr $"uv cache prune failed: ($pruned.stderr | str trim)" }
    }

    # only units whose file is gone: a real failure stays visible to dot status and the doctor
    let gone = ^systemctl --user list-units --state=failed --all --output=json | from json
        | where load == not-found | get unit
    if ($gone | is-not-empty) {
        let reset = ^systemctl --user reset-failed ...$gone | complete
        if $reset.exit_code != 0 { print --stderr $"reset-failed ($gone | str join ' ') failed: ($reset.stderr | str trim)" }
    }
}
