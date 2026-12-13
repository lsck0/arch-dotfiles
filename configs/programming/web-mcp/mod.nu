use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]

# the lab's searxng limiter admits only luca-pc, luca-notebook and the wireguard subnet

export def link [cfg: record] {
    let prefix = xdg data web-mcp
    let node_modules = $prefix | path join node_modules
    let wanted = (platform-has homelab) and (which npm | is-not-empty)

    let searxng = if $wanted {
        {
            type: stdio, command: ($node_modules | path join .bin mcp-searxng), args: []
            env: {SEARXNG_URL: $"https://search.($HOMELAB.domain)", DO_NOT_TRACK: "1"}
        }
    }

    [
        # mcp-searxng and every dependency at the lock's hashes; none needs an install script
        (if $wanted { mcp-npm web-mcp config/mcp $prefix --ignore-scripts })
        (mcp-servers {searxng: $searxng})
    ]
}
