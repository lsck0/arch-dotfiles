use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]

export const meta = {doc: "The agents' web search through the homelab's SearXNG"}

# the lab's searxng limiter admits only luca-pc, luca-notebook and the wireguard subnet
export def link [cfg: record] {
    let wanted = (platform-has homelab) and (command-exists npm)

    # mcp-searxng and every dependency at the lock's hashes; none needs an install script
    (mcp-npm web-mcp config/mcp (xdg data web-mcp) --ignore-scripts --wanted=$wanted --bin mcp-searxng --server searxng
        --env-vars {SEARXNG_URL: $"https://search.($HOMELAB.domain)", DO_NOT_TRACK: "1"})
}
