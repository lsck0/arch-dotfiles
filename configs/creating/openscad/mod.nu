use module.nu *
use std/assert

export const meta = {packages: {pacman: [openscad uv]}}

export const options = {mcp: $MCP_OPTION}

# MCP_FROZEN cuts off its deps (mcp-uvx); bump both together
const MCP_VERSION = "0.6.1"
const MCP_FROZEN = "2026-09-30"
# by the palette's light flag: the editor's scheme and the 3D view's
export const SCHEMES = {
    "1": {editor: "For Light Background", view: "Tomorrow"}
    "0": {editor: "For Dark Background", view: "Tomorrow Night"}
}

export def link [cfg: record] {
    assert (($MCP_FROZEN | into datetime) < (date now)) $"openscad: deps cut off at ($MCP_FROZEN) are not cut off yet"
    assert ($SCHEMES."1" != $SCHEMES."0") "openscad: light and dark look the same"
    if not (command-exists openscad) { return [] }
    [
        (ini-merge (xdg config OpenSCAD OpenSCAD.conf) {launcher: {showOnStartup: "false"}})
        (if $cfg.mcp {
            mcp-uvx openscad $"openscad-mcp==($MCP_VERSION)" $MCP_FROZEN [openscad-mcp] openscad_mcp --env-vars {
                FASTMCP_CHECK_FOR_UPDATES: "off", FASTMCP_SHOW_SERVER_BANNER: "false", FASTMCP_TELEMETRY_MODE: "off"
            }
        })
    ]
}

export def theme [cfg: record, wallpaper: string] {
    if not (command-exists openscad) { return [] }
    let light = palette-load | get --optional light | default "0"
    assert ($light in $SCHEMES) $"openscad: no scheme for the light flag ($light)"
    let scheme = $SCHEMES | get $light

    # stock schemes from /usr/share/openscad/color-schemes; the editor paper is the scheme's, not the qt palette's
    let schemes = {editor: {syntaxhighlight: $scheme.editor}, "3dview": {colorscheme: $scheme.view}}
    assert ($schemes | values | all { values | all { is-not-empty } }) "openscad: an empty scheme name shows its first one"
    [(ini-merge (xdg config OpenSCAD OpenSCAD.conf) $schemes)]
}
