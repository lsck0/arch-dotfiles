# grafana

This is the agents' `grafana` MCP server. It runs a pinned [mcp-grafana](https://github.com/grafana/mcp-grafana) over
stdio, read only. `grafana-mcp.nu` reads the url from the homelab's `lab.json` at `.monitoring.grafana` and the token
from secrets.

For setup, make a Grafana service account `claude` with role Viewer and put its token in
`configs/secrets/keys/grafana-mcp-token`. Without the file, the `secrets` profile or the `homelab` fact, nothing is
registered.

Check it with `claude mcp list | grep grafana`.
