use module.nu *
use ../../core/wallust/scripts/palette.nu [opacity-boost opacity-dim-text opacity-shell]
use ../../core/wallust/scripts/font.nu [font-load]

# desktop/ghostty: kitty takes over when it hangs, so a new window keeps ghostty's size
export const meta = {reads: [desktop/ghostty desktop/hyprland], packages: {pacman: [kitty]}}

# kitty's dim_opacity default 0.4 is its lowest
const DIM_OPACITY_MIN = 0.4
const GLASS = path self ../../../scripts/toggles/toggle-glass.nu

export def link [cfg: record] {
    let dir = xdg config kitty
    let ghostty = $cfg.deps."desktop/ghostty"
    [
        (file-render config/kitty.conf ($dir | path join kitty.conf) {
            CACHE: (xdg cache), STATE: (xdg state), WINDOW_COLUMNS: $ghostty.window_columns, WINDOW_ROWS: $ghostty.window_rows
        })
    ]
}

export def theme [cfg: record, wallpaper: string] {
    let font = font-load
    let opacity = opacity-shell (opacity-boost $cfg)
    let dim = opacity-dim-text $DIM_OPACITY_MIN | if $in == null { "" } else { $"dim_opacity ($in)\n" }

    [
        (file-text (xdg config kitty dotfiles-font.conf) $"font_family ($font.mono)\nfont_size ($font.size)\n" --generated)
        # toggle-glass.nu's overlay is solid's opacity or the saver's lift on this one: rewritten when this changes
        (file-text (xdg config kitty dotfiles-style.conf) $"background_opacity ($opacity)\n($dim)" --generated --then [$GLASS sync])
        # exit 1: kitty quit since the check, nothing left to reload
        (if (process-running kitty) { exec kitty-reload [sh -c 'pkill -USR1 -x kitty; [ $? -le 1 ]'] })
    ]
}
