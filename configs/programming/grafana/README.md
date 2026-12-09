# grafana

This is the agents' `grafana` MCP server. It runs a pinned [mcp-grafana](https://github.com/grafana/mcp-grafana) over
stdio, read only. `grafana-mcp.nu` takes the url from `platforms/homelab.nu` (`monitoring.grafana`, rendered from the
homelab's `lab.json`) and the token from the lab.

The lab mints the token for its service account `claude` (Viewer), rotates it after 30 days and lets it expire after
45, and publishes it as `grafana-claude.token` on the read-only share `nas.tokens`, which `core/nas` mounts at
`/mnt/labtokens`. Never make a token on that account by hand: the lab revokes it. Until `lab.json` names `nas.tokens`,
the wrapper reads the hand-placed copy `configs/secrets/keys/grafana-mcp-token`.

Before mcp-grafana starts, the wrapper probes `/api/org` with the token and exits with a message on an empty file, a
401 or 403, or an unreachable Grafana. Without the `secrets` profile or the `homelab` fact nothing is registered.

Check it with `claude mcp list | grep grafana`.
