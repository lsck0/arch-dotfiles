use module.nu *

# volatile: link reads the kubeconfig, which no input hash covers wherever KUBECONFIG points
export const meta = {packages: {pacman: [helm k9s kubecolor kubectl kubectx kubeseal minikube skaffold]}, volatile: true}

# kubernetes-mcp-server pinned by config/mcp's package-lock.json, 0.1.2 of 2026-11-04
const MCP_DIR = "config/mcp"
const MCP_PREFIX = "kubernetes-mcp"
const MCP_BIN = "kubernetes-mcp-server"

# read-only: it installs and registers on the first apply after a kubeconfig appears, on whatever context is current
export def link [cfg: record] {
    let kubeconfig = $env.KUBECONFIG? | default ($nu.home-dir | path join .kube config) | split row ":" | first
    let prefix = xdg data $MCP_PREFIX
    let wanted = ($kubeconfig | path exists) and (which npm | is-not-empty)

    let mcp = if $wanted {
        {type: stdio, command: ($prefix | path join node_modules .bin $MCP_BIN), args: [--read-only], env: {OTEL_SDK_DISABLED: "true"}}
    }

    [
        (shell-aliases kubernetes)
        (if $wanted { mcp-npm kubernetes $MCP_DIR $prefix --ignore-scripts })
        (mcp-servers {kubernetes: $mcp})
    ]
}
