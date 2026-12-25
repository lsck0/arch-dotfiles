use module.nu *
use ../zsh/scripts/shell-path.nu [shell-path-lines]
use ../wallust/scripts/palette.nu [ACCENT_RATIO palette-rgb readable-on rgb-to-hex]
use std/assert

export const meta = {deps: [core/wallust], packages: {pacman: [nushell]}, inputs: [/usr/bin/starship /usr/bin/zoxide], reads: [core/fastfetch]}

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
    assert ($n >= 0) $"nushell: a history of ($n) commands"
    let grouped = $n | into string | str replace --all --regex '(\d)(?=(\d{3})+$)' '${1}_'
    assert equal ($grouped | str replace --all "_" "" | into int) $n $"nushell: ($grouped) is another number"
    $grouped
}

export def link [cfg: record] {
    let vendor = xdg cache nushell
    assert ($cfg.edit_mode in $options.edit_mode.choices) $"nushell: no edit mode ($cfg.edit_mode)"
    # config.nu sources each from there by name
    let config = open --raw config/config.nu
    assert ($INITS | columns | all {|file| $config | str contains $"path join ($file)" }) "nushell: an init file config.nu never sources"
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

# config.nu sources the file at each start.
export def theme [cfg: record, wallpaper: string] {
    let p = palette-rgb nushell
    if $p == null { return [] }

    let text = $p | select c1 c2 c3 c4 c5 c6 | update cells { readable-on $p.bg }
    let colors = $text | merge {bg: $p.bg, fg: $p.fg, c8: ($p.c8 | readable-on $p.bg --ratio $ACCENT_RATIO)}
        | update cells { rgb-to-hex --prefix "#" } | rename --block { str uppercase }
    let wanted = open --raw config/colors.nu | parse --regex '@(?<slot>\w+)@' | get slot | uniq
    assert equal ($wanted | where $it not-in $colors) [] "nushell: a colour of colors.nu without a value"
    assert ($colors | values | all { $in =~ '^#[0-9A-F]{6}$' }) "nushell: a value of colors.nu that is no colour"
    file-render config/colors.nu (xdg cache wal colors-nushell.nu) $colors --generated
}
