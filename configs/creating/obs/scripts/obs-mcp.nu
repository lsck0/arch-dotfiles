#!/usr/bin/env -S nu --no-config-file
# obs-mcp with the websocket password read from obs's config at each start, so it never lands in ~/.claude.json

const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join scripts lib state.nu) [xdg]

def main []: nothing -> nothing {
    let bin = xdg data obs-mcp node_modules .bin obs-mcp

    if not ($bin | path exists) {
        print --stderr $"obs-mcp: ($bin) missing, rerun dot apply --user creating/obs \(it installs it with npm ci\)"
        exit 1
    }

    let ws_config = xdg config obs-studio plugin_config obs-websocket config.json

    if not ($ws_config | path exists) {
        print --stderr $"obs-mcp: ($ws_config) missing, rerun dot apply --user creating/obs"
        exit 1
    }

    let ws = open $ws_config
    if ($ws.server_password? | default "") == "" { error make {msg: $"obs-mcp: ($ws_config) has no password, rerun dot apply --user creating/obs"} }
    if $ws.server_port? not-in 1..65535 { error make {msg: $"obs-mcp: ($ws_config) names no port to reach obs on"} }
    $env.OBS_WEBSOCKET_PASSWORD = $ws.server_password
    $env.OBS_WEBSOCKET_URL = $"ws://127.0.0.1:($ws.server_port)"
    exec $bin
}
