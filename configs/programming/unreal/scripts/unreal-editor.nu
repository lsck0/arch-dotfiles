#!/usr/bin/env -S nu --no-config-file

const REPO = path self | path expand | path dirname --num-levels 5
use std/assert
use ($REPO | path join scripts lib state.nu) [xdg]
use ($REPO | path join configs programming unreal scripts mcp-port.nu) [MCP_PORT]

const EDITOR = "Engine/Binaries/Linux/UnrealEditor"
const ALL_TOOLSETS = "Engine/Plugins/Experimental/Toolsets/AllToolsets/AllToolsets.uplugin"
# both pull in the GameFeatures runtime, which logs load errors in every project without its asset manager rule
const TOOLSETS_SKIPPED = [GameFeaturesToolset ConversationToolset]

def --wrapped main [...args]: nothing -> nothing {
    assert ($MCP_PORT in 1024..65535) $"unreal-editor: the editor cannot listen on port ($MCP_PORT)"
    assert ([$EDITOR $ALL_TOOLSETS] | all { not ($in | str starts-with "/") }) "unreal-editor: a path of the engine leads out of it"
    # 5.8's sdl3 wayland driver renders at 1x and the compositor stretches it (blurry)
    $env.SDL_VIDEO_WAYLAND_SCALE_TO_DISPLAY = "1"

    let engine = [$env.UE_ROOT? (xdg data unreal-engine)] | compact --empty
        | where { $in | path join $EDITOR | path exists } | get --optional 0

    if $engine == null { print --stderr "unreal-editor: no engine (set UE_ROOT)"; exit 1 }

    let toolsets = try {
        open --raw ($engine | path join $ALL_TOOLSETS) | from json
        | get Plugins.Name | where $it not-in $TOOLSETS_SKIPPED | str join ","
    } catch {|err| print --stderr $"unreal-editor: no toolsets enabled: ($err.msg)"; "" }

    let enable_plugins = if ($toolsets | is-empty) { "ModelContextProtocol" } else { $"ModelContextProtocol,($toolsets)" }

    let zen_args = try {
        open --raw ($engine | path join Engine/Config/BaseEngine.ini) | lines
        | skip until { $in == "[Zen.AutoLaunch]" } | skip 1 | take until { str starts-with "[" }
        | where { str starts-with "ExtraArgs=" } | each { str substring 10.. } | str join "\n"
    } catch {|err| print --stderr $"unreal-editor: zen's own launch args dropped: ($err.msg)"; "" }

    (exec ($engine | path join $EDITOR) ...$args
        $"-EnablePlugins=($enable_plugins)"
        -ModelContextProtocolStartServer $"-ModelContextProtocolPort=($MCP_PORT)"
        "-ini:Engine:[HTTPServer.Listeners]:DefaultBindAddress=127.0.0.1"
        $"-ini:Engine:[Zen.AutoLaunch]:ExtraArgs=($zen_args) --http-forceloopback"
        -UDPMESSAGING_TRANSPORT_ENABLE=false -notraceserver)
}
