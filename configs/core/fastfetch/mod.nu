use module.nu *
use std/assert

export const meta = {packages: {pacman: [fastfetch]}}

export const options = {
    on_shell_start: {
        type: bool
        default: true
        doc: "Run fastfetch (system summary, local address) atop each new terminal (zsh, nushell) and tmux tab"
        label: "Fetch on shell start"
        scope: user
    }
}

export def link [cfg: record] {
    let modules = open --raw config/fastfetch.jsonc | from json | get modules
        | each {|m| if ($m | describe) == string { $m } else { $m.type } }
    assert ("os" in $modules) "fastfetch: the summary names no system"
    assert ("localip" in $modules) "fastfetch: on_shell_start promises the local address"
    file-copy config/fastfetch.jsonc (xdg config fastfetch config.jsonc)
}
