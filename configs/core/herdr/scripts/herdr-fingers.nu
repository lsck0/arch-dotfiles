#!/usr/bin/env -S nu --no-config-file
const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join scripts lib state.nu) [xdg]

# most specific first: a later match inside an earlier one is dropped
const PATTERNS = [
    r#'(?:https?://|git@|git://|ssh://|ftp://|file:///)[^\s()"'<>]+'#
    '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
    '\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b'
    '(?:[.\w\-~$@]+)?(?:/[.\w\-@]+)+/?'
    '\b0x[0-9a-fA-F]+\b'
    '\b[0-9a-f]{7,128}\b'
    '\b[0-9]{4,}\b'
]
const FZF_ARGS = [
    --prompt "> " --border none --no-scrollbar --pointer " " --marker " " --gutter " " --no-sort
    --bind "ctrl-o:execute-silent(setsid -f xdg-open {} >/dev/null 2>&1)+abort"
]

# Pick a url, uuid, ip, path, hash or number from the visible herdr pane onto the clipboard, like tmux-fingers.
def main []: nothing -> nothing {
    let pane = $env.HERDR_ACTIVE_PANE_ID? | default ""
    if $pane == "" { error make {msg: "HERDR_ACTIVE_PANE_ID unset: run from a herdr key command"} }
    let text = ^herdr pane read $pane --source visible

    let tokens = $text | lines | reverse
        | each {|line| $PATTERNS | each {|p| $line | parse --regex $"\(?<m>($p)\)" | get m } | flatten }
        | flatten
        | reduce --fold [] {|t, kept| if ($kept | any { str contains $t }) { $kept } else { $kept | append $t } }

    if ($tokens | is-empty) { return }
    # the theme's fzf colours, as every shell's fzf, whatever env the herdr server started with
    let colors = xdg cache wal colors-fzf
    if ($colors | path exists) { $env.FZF_DEFAULT_OPTS_FILE = $colors }
    let picked = try { $tokens | str join "\n" | ^fzf ...$FZF_ARGS } catch { "" } | str trim --right
    if $picked == "" { return }
    if (which wl-copy | is-empty) { print $picked; return }

    $picked | ^wl-copy --trim-newline
}
