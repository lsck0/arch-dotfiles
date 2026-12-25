#!/usr/bin/env -S nu --no-config-file
# no gamemode or MANGOHUD=1 on the client: one breaks the webhelper's websocket, fossilize_replay aborts at exit

# dispatch.nu's own imports resolve against the engine's lib, as games-route's -I does for a dispatcher
use std/assert

const NU_LIB_DIRS = [(path self ../../../../scripts/lib)]
use ../../../../scripts/lib/state.nu [xdg]
use ../../../base/networkmanager/scripts/lib/dispatch.nu [VPN_IFACE]
use steam-launch-options.nu [steam-open]

const SELF = path self
const GROUP = "vpn-bypass"
const GAMES_RUN = "/usr/local/bin/games-run"
# The env pkexec clears, kept off its logged argv; the child removes it, so one left after pkexec means it never ran.
const STASH_NAME = "steam-launch.env"
# set by nushell itself, refused by load-env
const ENV_AUTOMATIC = [PWD FILE_PWD CURRENT_FILE]
const LAUNCH_OPTIONS = path self steam-launch-options.nu

def --env stash-load [stash: path]: nothing -> nothing {
    assert equal ($stash | path basename) $STASH_NAME $"stash-load: ($stash) is no stash"
    let text = open --raw $stash
    rm --force $stash
    assert (not ($stash | path exists)) $"stash-load: ($stash) stays, the parent would take steam for never started"
    $text | split row (char nul) | where $it != "" | parse --regex '(?s)^(?<k>[^=]+)=(?<v>.*)$'
    | where k not-in $ENV_AUTOMATIC | transpose --header-row --as-record | load-env
}

# Steam in group vpn-bypass after one key touch via games-run; unasked with no vpn up or Steam already running.
def --wrapped main [...args]: nothing -> nothing {
    assert ($GAMES_RUN | str starts-with "/usr/local/bin/") $"steam-launch: ($GAMES_RUN) is not the policy's path"
    assert equal ($SELF | path parse | get stem) steam-launch "steam-launch: pkexec would start another script"
    let stash = xdg runtime $STASH_NAME

    if (^id -gn | str trim) == $GROUP {
        if ($stash | path exists) { stash-load $stash }
    } else if not (steam-open) and ($"/sys/class/net/($VPN_IFACE)" | path exists) and ($GAMES_RUN | path exists) and (which pkexec | is-not-empty) {
        ^env -0 | save --force $stash
        let code = try { ^pkexec --keep-cwd $GAMES_RUN $SELF ...$args; 0 } catch {|e| $e.exit_code? | default 1 }
        if not ($stash | path exists) { exit $code }
        rm --force $stash
    }

    # a failed fill must not keep Steam from starting: its message goes to the journal, dot's step retries it
    try { ^$nu.current-exe --no-config-file $LAUNCH_OPTIONS } catch {|e| print --stderr $"steam-launch: ($e.msg)" }
    $env.OBS_VKCAPTURE = "1"
    exec /usr/bin/steam ...$args
}
