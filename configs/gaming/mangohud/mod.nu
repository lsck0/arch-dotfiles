use module.nu *
use std/assert
use ../../core/wallust/scripts/palette.nu [condition-bg palette-rgb readable-on rgb-to-hex wal-colors-file]

export const meta = {packages: {pacman: [lib32-mangohud mangohud socat]}}

export const options = {
    font_size: {
        type: int
        default: 18
        doc: "MangoHud overlay text size in pixels, MangoHud.conf font_size"
        label: "Overlay font size"
        min: 8
        max: 64
        scope: user
    }
    position: {
        type: string
        default: top-left
        doc: "MangoHud overlay corner, MangoHud.conf position"
        label: "Overlay position"
        choices: [top-left top-center top-right middle-left middle-right bottom-left bottom-center bottom-right]
        scope: user
    }
}

# the overlay's colour keys and the palette slot each takes, as MangoHud's stock colours pick them
const COLOR_SLOTS = {
    gpu_color: c2, cpu_color: c4, vram_color: c5, ram_color: c5, engine_color: c1, io_color: c6, frametime_color: c2
    wine_color: c1
}

# The colour lines, readable on the palette's background; none without a palette, so MangoHud keeps its own.
def colors-text []: nothing -> string {
    # link runs before a fresh install's first theme: no colors.json yet is that quiet state, not a read error
    if not (wal-colors-file | path exists) { return "" }
    let p = palette-rgb mangohud
    if $p == null { return "" }
    let bg = $p.bg | condition-bg
    assert ($COLOR_SLOTS | values | all { $in in $p }) $"colors-text: a slot of ($COLOR_SLOTS | values) is not in the palette"
    let accents = $COLOR_SLOTS | items {|key, slot| $"($key)=($p | get $slot | readable-on $bg | rgb-to-hex)" }
    let text = [$"background_color=($bg | rgb-to-hex)" $"text_color=($p.fg | readable-on $bg | rgb-to-hex)" ...$accents] | str join "\n"
    assert ($text | lines | all { $in =~ '^\w+_color=[0-9A-F]{6}$' }) $"colors-text: MangoHud skips a line it cannot read: ($text)"
    $text
}

# Read at each game start, so a theme switch reaches the next one.
def config [cfg: record]: nothing -> record {
    assert ($cfg.position in $options.position.choices) $"config: position ($cfg.position)"
    assert ($cfg.font_size >= $options.font_size.min) $"config: font size ($cfg.font_size)"
    assert ($cfg.font_size <= $options.font_size.max) $"config: font size ($cfg.font_size)"
    let values = {FONT_SIZE: $cfg.font_size, POSITION: $cfg.position, COLORS: (colors-text)}
    let file = file-render config/MangoHud.conf (xdg config MangoHud MangoHud.conf) $values --generated
    assert ($file.content !~ '@[A-Z_]+@') "config: MangoHud.conf keeps a placeholder"
    $file
}

export def link [cfg: record] {
    let decls = [
        (config $cfg)
        (link-commands scripts/mangohud-toggle.nu)
    ]

    assert equal ($decls | decls-flatten | where kind == link | length) 1 "link: the toggle a key runs is not linked"
    $decls
}

export def theme [cfg: record, wallpaper: string] {
    let decls = [(config $cfg)]
    assert ($decls | all { $in.generated }) "theme: the next theme switch would stop at its own last file as changed by hand"
    $decls
}
