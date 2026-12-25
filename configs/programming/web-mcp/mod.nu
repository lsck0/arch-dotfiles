use std/assert
use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]

export const meta = {doc: "The agents' web search through the homelab's SearXNG"}

# the lab's searxng limiter admits only luca-pc, luca-notebook and the wireguard subnet
export def link [cfg: record] {
    let wanted = (platform-has homelab) and (command-exists npm)
    let server = open config/mcp/package.json | get dependencies."mcp-searxng"
    assert ($server =~ '^\d+\.\d+\.\d+$') $"web-mcp: the server floats at ($server)"
    assert ($HOMELAB.domain =~ '^[a-z0-9.-]+$') $"web-mcp: ($HOMELAB.domain) is no bare domain to put search. in front of"

    # mcp-searxng and every dependency at the lock's hashes; none needs an install script
    (mcp-npm web-mcp config/mcp (xdg data web-mcp) --ignore-scripts --wanted=$wanted --bin mcp-searxng --server searxng
        --env-vars {SEARXNG_URL: $"https://search.($HOMELAB.domain)", DO_NOT_TRACK: "1"})
}
