use module.nu *
use scripts/shell-path.nu [shell-path-lines]
use std/assert

export const meta = {
    packages: {pacman: [fzf-tab-git oh-my-zsh-git zsh zsh-autosuggestions zsh-completions zsh-syntax-highlighting]}
    reads: [core/fastfetch]
}

export const options = {
    history_size: {
        type: int
        default: 5000
        doc: "Commands the history keeps, HISTSIZE and SAVEHIST"
        label: "History size"
        min: 0
        scope: user
    }
}

export def link [cfg: record] {
    let zshrc = open --raw config/zshrc
    # a comment sign in place of it is how on_shell_start turns the line off
    assert ($zshrc =~ '(?m)^@FASTFETCH_OFF@\[\[ .* && fastfetch$') "zsh: the switch no longer covers the whole fetch line"
    assert ($zshrc =~ '(?m)^@SHELL_PATH@$') "zsh: the path lines would land inside another"
    [
        (file-render config/zshrc (xdg config zsh .zshrc) {
            HISTORY_SIZE: $cfg.history_size
            SHELL_PATH: (shell-path-lines zsh)
            # core/fastfetch's on_shell_start: off, the fetch line is a comment
            FASTFETCH_OFF: (if $cfg.deps."core/fastfetch".on_shell_start { "" } else { "# " })
        })
        (file-copy config/zshenv ($nu.home-dir | path join .zshenv))
        (link-commands scripts/fence.sh)
        (files-into (xdg config environment.d) config/no-telemetry.conf)
    ]
}
