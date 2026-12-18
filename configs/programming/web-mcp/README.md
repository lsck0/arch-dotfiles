# web-mcp

This gives the agents web search. The `searxng` MCP server is `mcp-searxng`, pinned with its dependencies by
`config/mcp/package-lock.json` and installed with `npm ci`. It asks the homelab's `https://search.<domain>`, which
answers JSON to luca-pc, luca-notebook and wireguard without a login or rate limit. There is no key and no paid API. It
is registered only with the `homelab` platform fact.

This prints a nonzero result count when it works.

```bash
curl -s -H 'Accept: application/json' 'https://search.lsck0.dev/search?q=test&format=json' | jq '.results | length'
```
