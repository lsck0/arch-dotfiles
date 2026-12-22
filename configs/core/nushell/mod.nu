use module.nu *
use ../zsh/scripts/shell-path.nu [shell-path-lines]

export const meta = {packages: {pacman: [nushell]}, inputs: [/usr/bin/starship /usr/bin/zoxide], reads: [core/fastfetch]}

# the indent of env.nu's PATH append list, where @SHELL_PATH@ sits
const ENV_PATH_INDENT = "        "

export const options = {
    edit_mode: {
        type: string
        default: emacs
        doc: "Line editor keymap"
        label: "Edit mode"
        choices: [emacs vi]
        scope: user
    }
    history_size: {
        type: int
        default: 100000
        doc: "Commands the history keeps"
        label: "History size"
        min: 0
        scope: user
    }
}

const INITS = {starship.nu: [starship init nu], zoxide.nu: [zoxide init nushell]}

# nu's own spelling of a large int, as config.nu writes it: 100_000
def int-grouped [n: int]: nothing -> string {
    $n | into string | str replace --all --regex '(\d)(?=(\d{3})+$)' '${1}_'
}

export def link [cfg: record] {
    let vendor = xdg cache nushell
    [
        (file-render config/env.nu (xdg config nushell env.nu) {
            SHELL_PATH: (shell-path-lines nu | str replace --all "\n" $"\n($ENV_PATH_INDENT)")
        })
        (file-render config/config.nu (xdg config nushell config.nu) {
            EDIT_MODE: $cfg.edit_mode, HISTORY_SIZE: (int-grouped $cfg.history_size)
            # core/fastfetch's on_shell_start: off, the fetch looks for a command named "", which never exists
            FASTFETCH: (if $cfg.deps."core/fastfetch".on_shell_start { "fastfetch" } else { '""' })
        })
        # starship writes the path it ran from into its init: /usr/sbin or /usr/bin by the caller's PATH order (sbin links
        # to bin), so the binary runs from its resolved path and the file stays put between callers
        ($INITS | items {|file, argv|
            let bin = which $argv.0 | get --optional 0.path
            if $bin != null {
                file-text ($vendor | path join $file) $"(^($bin | path expand) ...($argv | skip 1))\n" --generated
            }
        })
    ]
}
