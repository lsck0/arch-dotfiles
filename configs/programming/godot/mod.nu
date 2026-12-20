use module.nu *
use ../../base/nftables/mod.nu [devtools-guard]

export const meta = {packages: {pacman: [godot npm rsync]}}

# bump with config/mcp/package.json's godot-mcp-server: the bridge and the addon speak one release's protocol
const URL = "https://github.com/tomyud1/godot-mcp.git"
const COMMIT = "2c1f30088437d9d842eb6b32069f93b979e718ec" # committed 2026-10-17
# the editor's GDScript LSP listens only while a project is open; the bridge's own port is no sign of the editor
const EDITOR_LSP = "127.0.0.1:6005"
# the bridge's websocket for the editor addon, fixed upstream
const BRIDGE_PORT = 6505

export def link [cfg: record] {
    [
        (fetch-git $URL $COMMIT (xdg data godot-mcp))
        # the bridge and every dependency at the lock's hashes; none needs an install script
        (mcp-npm godot-mcp config/mcp (xdg data godot-mcp-server) --ignore-scripts)
        (link-commands scripts/godot-mcp-addon.nu)
        (mcp-command godot-mcp scripts/godot-mcp.nu --gate {probe: $EDITOR_LSP, app: "the Godot editor (a project open)"})
    ]
}

# whoever reaches the bridge drives the open editor: fw-devtools (base/nftables) keeps every uid but the owners off it
export def system [cfg: record] {
    devtools-guard godot $BRIDGE_PORT
}
