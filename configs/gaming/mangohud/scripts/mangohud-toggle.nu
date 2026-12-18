#!/usr/bin/env -S nu --no-config-file
# flips the focused game's hud via its control socket; --all flips every game's

const SOCKET_PREFIX = "@mangohud-"
const COMMAND_HUD = ":hud;"
# a dead game can leave its socket name behind: the write is bounded
const SEND_TIMEOUT_S = "2"

def sockets []: nothing -> list<string> {
    open --raw /proc/net/unix | lines | skip 1 | each { split row " " | last }
    | where { str starts-with $SOCKET_PREFIX } | uniq
}

def send [socket: string]: nothing -> nothing {
    $COMMAND_HUD | ^timeout $SEND_TIMEOUT_S socat -u - $"ABSTRACT-CONNECT:($socket | str substring 1..)" | complete | ignore
}

# the focused window's control socket name; empty without hyprctl or an answer from it
def focused-socket []: nothing -> string {
    if (which hyprctl | is-empty) { return "" }
    let pid = try { ^hyprctl activewindow -j | from json | get pid } catch { return "" }
    $"($SOCKET_PREFIX)($pid)"
}

def main [--all]: nothing -> nothing {
    let live = sockets
    let target = if $all { "" } else { focused-socket }
    # no focused game's socket (unfocused, alt-tabbed away, hyprctl unavailable): every running one
    let picked = if ($target | is-empty) or $target not-in $live { $live } else { [$target] }

    for socket in $picked { send $socket }
}
