use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]

const VERSION = "2.2.0"
const SHA256 = "f93bfbd94cde68cc2e43cf5ba55da4f8e28b1a36b14fb14dadd566fc36b1312b" # released 2026-11-02
const URL = $"https://github.com/grafana/mcp-grafana/releases/download/v($VERSION)/mcp-grafana_Linux_x86_64.tar.gz"

export def link [cfg: record] {
    let wanted = (profile-has secrets) and (platform-has homelab)
    # the lab's token share (core/nas) once lab.json names it, else the hand-placed copy in keys/
    let token = secret-path keys grafana-mcp-token
    let readable = $HOMELAB.nas.tokens? != null or (secret-is-plaintext $token)
    if not $wanted or not $readable {
        if $wanted { log-warn $"no nas.tokens in platforms/homelab.nu and no readable ($token), skipping \(README.md\)" }
        return (mcp-servers {grafana: null})
    }
    let dest = xdg data mcp-grafana mcp-grafana
    [
        (fetch-file $URL $SHA256 $dest --mode 755 --extract mcp-grafana)
        (mcp-command grafana scripts/grafana-mcp.nu)
    ]
}
