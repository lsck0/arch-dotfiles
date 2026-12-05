# trmnl-claude

Shows Claude Code usage on the TRMNL display. `trmnl-claude.nu` ports `claude_trmnl.py` from
[emaspa/trmnl-claude](https://github.com/emaspa/trmnl-claude) at `37be9a7e` and reads limits from the API's rate-limit
headers. Each panel has one `poster` machine.

For setup, put `TRMNL_PLUGIN_UUID=...` into `configs/secrets/keys/trmnl-claude.env` and paste each
`config/template-*.html` into the plugin's markup editor.

```bash
./scripts/trmnl-claude.nu --dry-run   # print the payload
./scripts/trmnl-claude.nu             # post once
journalctl --user -u trmnl-claude -n 20
```
