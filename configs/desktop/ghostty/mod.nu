use module.nu *
use std/assert
use ../../core/wallust/scripts/palette.nu [opacity-boost opacity-dim-text opacity-shell]
use ../../core/wallust/scripts/font.nu [font-load]

export const meta = {deps: [desktop/kitty], reads: [core/wallust desktop/hyprland], packages: {pacman: [ghostty xdg-terminal-exec]}}

export const options = {
    cursor_style: {
        type: string
        default: block
        choices: [block bar underline block_hollow]
        doc: "Text cursor shape"
        label: "Cursor style"
        scope: user
    }
    cursor_blink: {type: bool, default: true, doc: "Text cursor blinks", label: "Cursor blink", scope: user}
    window_columns: {
        type: int
        default: 115
        doc: "A new window's width in cells, kitty's too"
        label: "Window columns"
        min: 20
        max: 500
        scope: user
    }
    window_rows: {type: int, default: 35, doc: "A new window's height in cells, kitty's too", label: "Window rows", min: 5, max: 200, scope: user}
    scroll_multiplier: {
        type: float
        default: 1.5
        doc: "Mouse and touchpad scroll distance multiplier"
        label: "Scroll speed"
        min: 0.1
        max: 10.0
        step: 0.1
        scope: user
    }
}

const SERVICE = "app-com.mitchellh.ghostty.service"
const RELOAD = path self scripts/ghostty-reload.sh
const GLASS = path self ../../../scripts/toggles/toggle-glass.nu
# faint (SGR 2) text is the foreground at faint-opacity, ghostty's default 0.5 its lowest
const FAINT_OPACITY_MIN = 0.5

export def link [cfg: record] {
    let config = xdg config
    let apps = xdg data applications
    let scale = xwayland-scale-for $cfg

    assert ($scale >= 1) $"ghostty: GDK_SCALE=($scale) for what a tab runs"

    let main = file-render config/config ($config | path join ghostty config) {
        CACHE: (xdg cache), CONFIG: $config, STATE: (xdg state), CURSOR_STYLE: $cfg.cursor_style, CURSOR_BLINK: $cfg.cursor_blink
        WINDOW_COLUMNS: $cfg.window_columns, WINDOW_ROWS: $cfg.window_rows, SCROLL_MULTIPLIER: $cfg.scroll_multiplier
    } --then [$RELOAD]
    assert ($main.content !~ '@[A-Z_]+@') "ghostty: a placeholder of config/config no option fills"
    # each optional include is skipped without a word when its name differs
    let included = [ghostty-style.conf ghostty-font.conf ghostty-env.conf ghostty-powersave.conf]
    let missing = $included | where {|file| $main.content !~ $"config-file=\\?.*/($file)" }
    assert equal $missing [] "ghostty: config/config includes no such file"

    [
        $main
        (link-commands scripts/ghostty-window.sh scripts/ghostty-reload.sh)
        (file-render config/ghostty-new-window.desktop ($apps | path join ghostty-new-window.desktop) {HOME: $nu.home-dir})
        (file-copy config/xdg-terminals.list ($config | path join xdg-terminals.list))
        (file-link (xdg runtime toggles ghostty-powersave.conf) (xdg cache ghostty-powersave.conf))
        # GDK_SCALE only for what a tab runs, so ghostty's own gtk keeps the compositor's fractional scale
        (file-text ($config | path join dotfiles ghostty-env.conf) $"env = GDK_SCALE=($scale)\n")
        (dropin $SERVICE services/override.conf)
        (dropin app-ghostty-surface-transient-.scope services/surface.conf)
        (unit-enable $SERVICE)
    ]
}

export def theme [cfg: record, wallpaper: string] {
    let config = xdg config
    let font = font-load
    let fragment = $"font-family = ($font.mono)\nfont-family = Symbols Nerd Font Mono\nfont-size = ($font.size)\n"
    let faint = opacity-dim-text $FAINT_OPACITY_MIN | if $in == null { "" } else { $"faint-opacity = ($in)\n" }
    let opacity = opacity-shell (opacity-boost $cfg)
    assert ($opacity > 0.0 and $opacity <= 1.0) $"ghostty: a background opacity of ($opacity)"
    let style = $"background-opacity = ($opacity)\n($faint)"

    [
        (file-text ($config | path join dotfiles ghostty-font.conf) $fragment --generated)
        # toggle-glass.nu's overlay is solid's opacity or the saver's lift on this one: rewritten when this changes
        (file-text ($config | path join dotfiles ghostty-style.conf) $style --generated --then [$GLASS sync])
        (if (process-running ghostty) {
            exec ghostty-reload [$RELOAD]
        })
    ]
}
