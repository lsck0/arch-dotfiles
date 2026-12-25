#!/usr/bin/env -S nu --no-config-file
# flips the focused game's hud via its control socket; --all flips every game's

use std/assert

const SOCKET_PREFIX = "@mangohud-"
const COMMAND_HUD = ":hud;"
# a dead game can leave its socket name behind: the write is bounded
const SEND_TIMEOUT_S = "2"

def sockets []: nothing -> list<string> {
    assert ($SOCKET_PREFIX | str starts-with "@") $"sockets: /proc/net/unix writes an abstract name with an @, not ($SOCKET_PREFIX)"
    open --raw /proc/net/unix | lines | skip 1 | each { split row " " | last }
    | where { str starts-with $SOCKET_PREFIX } | uniq
}

def send [socket: string]: nothing -> nothing {
    assert ($socket | str starts-with $SOCKET_PREFIX) $"send: ($socket) is no hud socket"
    assert ($COMMAND_HUD =~ '^:\w+;$') $"send: ($COMMAND_HUD) is no command to mangohud"
    assert ($SEND_TIMEOUT_S =~ '^\d$') $"send: a timeout of ($SEND_TIMEOUT_S) s leaves the key hanging"
    $COMMAND_HUD | ^timeout $SEND_TIMEOUT_S socat -u - $"ABSTRACT-CONNECT:($socket | str substring 1..)" | complete | ignore
}

# the focused window's control socket name; empty without hyprctl or an answer from it
def focused-socket []: nothing -> string {
    assert ($SOCKET_PREFIX | str ends-with "-") $"focused-socket: ($SOCKET_PREFIX) runs into the pid"
    if (which hyprctl | is-empty) { return "" }
    let pid = try { ^hyprctl activewindow -j | from json | get pid } catch { return "" }
    $"($SOCKET_PREFIX)($pid)"
}

def main [--all]: nothing -> nothing {
    let live = sockets
    let target = if $all { "" } else { focused-socket }
    # no focused game's socket (unfocused, alt-tabbed away, hyprctl unavailable): every running one
    let picked = if ($target | is-empty) or $target not-in $live { $live } else { [$target] }

    assert ($picked | all { $in in $live }) $"mangohud-toggle: ($picked) is not listening"
    assert (not $all or $picked == $live) "mangohud-toggle: --all left a game out"
    assert (($live | is-empty) or ($picked | is-not-empty)) "mangohud-toggle: a game runs and none is picked"
    for socket in $picked { send $socket }
}
