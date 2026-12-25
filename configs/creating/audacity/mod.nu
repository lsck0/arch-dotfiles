use module.nu *
use scripts/theme-restore.nu [audacity-theme]
use std/assert

export const meta = {packages: {pacman: [audacity uv]}}

export const options = {mcp: $MCP_OPTION}

# MCP_FROZEN cuts off its deps (mcp-uvx); bump both together
const MCP_VERSION = "0.1.23"
const MCP_FROZEN = "2026-10-14"
const SCRIPT_PIPE = "/usr/lib/audacity/modules/mod-script-pipe.so"
# without prefs and app version audacity takes the config for a first run and resets it
const PREFS_VERSION = "1.1.1r1"

export def link [cfg: record] {
    if not (command-exists audacity) or not ($SCRIPT_PIPE | path exists) { return [] }
    let built = ls $SCRIPT_PIPE | get 0.modified | format date "%Y-%m-%dT%H:%M:%S"
    assert (($MCP_FROZEN | into datetime) < (date now)) $"audacity: deps cut off at ($MCP_FROZEN) are not cut off yet"
    assert ("mod-script-pipe" == ($SCRIPT_PIPE | path parse | get stem)) $"audacity: ($SCRIPT_PIPE) is not the module enabled for the mcp"
    let cfg_file = xdg config audacity audacity.cfg
    let version = package-version audacity | default "" | parse --regex '(?<Major>\d+)\.(?<Minor>\d+)\.(?<Micro>\d+)' | get --optional 0
    assert ($PREFS_VERSION != "") "audacity: it would take the config for a first run and reset it"

    [
        (if $version != null { ini-merge $cfg_file {"": {PrefsVersion: $PREFS_VERSION}, Version: $version} --missing-only })
        (ini-merge $cfg_file {
            GUI: {ShowSplashScreen: 0}
            Module: {mod-script-pipe: 1}
            ModulePath: {mod-script-pipe: $SCRIPT_PIPE}
            # the .so's mtime, so an upgrade re-enables the module
            ModuleDateTime: {mod-script-pipe: $built}
        })
        # its exit rewrites the cfg with the theme it started with, so a switch made while it ran would not last
        (user-hook audacity-theme scripts/theme-restore.nu --watch ["%h/.config/audacity/audacity.cfg"])
        (if $cfg.mcp {
            (mcp-uvx audacity $"audacity-mcp-server==($MCP_VERSION)" $MCP_FROZEN [audacity-mcp] audacity_mcp.tool_registry
                --env-vars {HF_HUB_DISABLE_TELEMETRY: "1"} --gate {probe: "process:audacity", app: Audacity})
        })
    ]
}

export def theme [cfg: record, wallpaper: string] {
    if not (command-exists audacity) { return [] }
    # a switch while it runs: its exit save reverts this merge, the audacity-theme hook redoes it
    let merge = ini-merge (xdg config audacity audacity.cfg) {GUI: {Theme: (audacity-theme)}}
    assert (open --raw scripts/theme-restore.nu | str contains "audacity audacity.cfg") "audacity: the hook repairs another file than this writes"
    [$merge]
}
