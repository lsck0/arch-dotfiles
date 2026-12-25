use std/assert
use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]

export const meta = {doc: "The agents' read-only grafana MCP server for the homelab's metrics and logs"}

const VERSION = "2.2.0"
const SHA256 = "f93bfbd94cde68cc2e43cf5ba55da4f8e28b1a36b14fb14dadd566fc36b1312b" # released 2026-11-02
const URL = $"https://github.com/grafana/mcp-grafana/releases/download/v($VERSION)/mcp-grafana_Linux_x86_64.tar.gz"

export def link [cfg: record] {
    let wanted = (profile-has secrets) and (platform-has homelab)

    # the token is on the lab's token share, which core/nas mounts; the wrapper probes it on every start
    if not $wanted or $HOMELAB.nas.tokens? == null {
        if $wanted { log-warn "grafana: platforms/homelab.nu names no nas.tokens, skipping (README.md)" }
        return (mcp-servers {grafana: null})
    }

    let dest = xdg data mcp-grafana mcp-grafana
    let wrapper = open --raw scripts/grafana-mcp.nu
    assert ($wrapper | str contains "xdg data mcp-grafana mcp-grafana") $"grafana: the wrapper starts another binary than ($dest)"
    assert ($wrapper | str contains "--disable-write") "grafana: the agents' server could write to the lab's grafana"

    [
        (fetch-file $URL $SHA256 $dest --mode 755 --extract mcp-grafana)
        (mcp-command grafana scripts/grafana-mcp.nu)
    ]
}
