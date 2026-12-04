use module.nu *

# nietzschian-debugger reads ANTHROPIC_API_KEY from the environment; this module only installs it.
export const meta = {packages: {pacman: [uv]}}

const URL = "https://github.com/DilawarShafiq/nietzschian-debugger"
# v0.5.2, 2026-10-28; the commit pins the tool, --exclude-newer freezes its floating deps (anthropic, click, rich)
const COMMIT = "b71b3c7f00652159d689fdcaa2ebc06bb6aeca55"
const FROZEN = "2026-10-28"
const PIN = $"($COMMIT) ($FROZEN)"

export def link [cfg: record] {
    if (which uv | is-empty) { return [] }
    [(step install --key $PIN --undo [uv tool uninstall nietzschian-debugger] --network)]
}

export def install []: nothing -> nothing {
    ^uv tool install -q --force --exclude-newer $FROZEN $"nietzschian-debugger @ git+($URL)@($COMMIT)"
}
