use module.nu *
use ../wallust/scripts/palette.nu [
    ACCENT_RATIO TEXT_RATIO blend-floor hex-to-rgb mix passes readable-on rgb-to-hex tone-map
]
use std/assert

# tmux's popup runner, read from the checkout: the pane dir's direnv env, and a missing tool waits for a key
const POPUP = "$DOTFILES/configs/core/tmux/scripts/popup.nu -e"

export const meta = {deps: [core/cli core/wallust], packages: {pacman: [herdr-bin]}}

export const options = {
    prefix: {
        type: string
        default: ctrl+q
        doc: "herdr prefix key, in herdr key syntax"
        label: "Prefix key"
        # lands inside a toml string: a quote or backslash would end it
        pattern: '^[^"\\\s]+$'
        scope: user
    }
    sidebar_width: {
        type: int
        default: 20
        doc: "Sidebar width in columns"
        label: "Sidebar width"
        min: 14
        max: 30
        scope: user
    }
}

const BLOCK = '(?s)(# BEGIN PYWAL THEME\n).*?(# END PYWAL THEME)'
const DARK_FLOOR = 0.16
const BLENDS = {
    active_row_bg: 0.06, selection_bg: 0.11, surface_dim: 0.0, surface0: 0.08, surface1: 0.14, overlay0: 0.22
    overlay1: 0.34, subtext0: 0.65
}
# herdr draws text in these; floors hold on selection_bg, the text surface nearest the foreground
export const TEXT_FLOORS = {overlay0: $ACCENT_RATIO, overlay1: $TEXT_RATIO, subtext0: $TEXT_RATIO}
const TEXT_STEP = 0.02
const RELOAD = path self scripts/herdr-reload.nu

# The first blend of fg into bg from t up that reaches ratio on surface, else fg walked toward white or black.
def text-blend [bg: list<float>, fg: list<float>, surface: list<float>, t: float, ratio: float]: nothing -> list<float> {
    assert ($t >= 0.0) $"herdr: a blend from ($t), below the background"
    # above it neither white nor black reaches the ratio on every surface
    assert ($ratio <= $TEXT_RATIO) $"herdr: no text reaches ($ratio):1 on every surface"
    let found = blend-floor $bg $fg $surface $t $TEXT_STEP $ratio
    let text = if $found == null { $fg | readable-on $surface --ratio $ratio } else { mix $bg $fg $found }
    assert (passes $text $surface $ratio) $"herdr: a text colour misses ($ratio):1 on the selection"
    $text
}

# The [theme.custom] keys and colours for palette p (a `palette-load` record).
export def theme-custom [p: record]: nothing -> list<list<string>> {
    assert ($TEXT_FLOORS | columns | all { $in in $BLENDS }) "herdr: a contrast floor for a key that is never blended"
    assert ($p.light in ["0" "1"]) $"herdr: a palette is light or dark, not ($p.light)"
    let bg = if $p.light == "1" { $p.bg_conditioned } else {
        $p.bg_conditioned | hex-to-rgb | tone-map --lo $DARK_FLOOR --hi 1.0 | rgb-to-hex --prefix "#"
    }

    let bg_rgb = $bg | hex-to-rgb
    let fg_rgb = $p.fg | hex-to-rgb
    let surface = mix $bg_rgb $fg_rgb $BLENDS.selection_bg

    let rgb = $BLENDS | items {|key, blend|
        let floor = $TEXT_FLOORS | get --optional $key
        [$key (if $floor == null { mix $bg_rgb $fg_rgb $blend } else { text-blend $bg_rgb $fg_rgb $surface $blend $floor })]
    } | into record
    let hex = $rgb | update cells { rgb-to-hex --prefix "#" | str lowercase }

    let custom = [
        [sidebar_bg reset] [panel_bg reset] [active_row_bg $hex.active_row_bg] [selection_bg $hex.selection_bg]
        [accent $p.c4] [red $p.c1] [green $p.c2] [surface_dim $hex.surface_dim] [surface0 $hex.surface0]
        [surface1 $hex.surface1] [overlay0 $hex.overlay0] [overlay1 $hex.overlay1] [text $p.fg] [subtext0 $hex.subtext0]
        [yellow $p.c3] [blue $p.c4] [mauve $p.c5] [teal $p.c6] [peach $p.c11]
    ]
    assert equal ($custom | each { first } | uniq --repeated) [] "herdr: toml refuses a key set twice"
    assert ($custom | skip 2 | all { $in.1 =~ '^#[0-9A-Fa-f]{6}$' }) "herdr: a theme key without a colour"
    $custom
}

def config-text [cfg: record]: nothing -> string {
    let source = open --raw config/config.toml | text-render {PREFIX: $cfg.prefix, SIDEBAR_WIDTH: $cfg.sidebar_width, POPUP: $POPUP}
    assert not ($source =~ '@[A-Z_]+@') "herdr: config.toml holds a placeholder without a value"
    assert ($source =~ $BLOCK) "herdr: config.toml lost its theme markers, every theme would be dropped"
    let p = palette-load

    if $p == null { return $source }
    let block = theme-custom $p | each {|kv| $'($kv.0) = "($kv.1)"' } | prepend "[theme.custom]" | str join "\n"
    let themed = $source | str replace --regex $BLOCK $"${1}($block)\n${2}"
    assert ($themed | str contains $block) "herdr: the theme did not reach config.toml"
    assert equal ($themed | from toml | reject theme) ($source | from toml | reject --optional theme) "herdr: the theme changed a setting"
    $themed
}

def config [cfg: record]: nothing -> record {
    assert ($RELOAD | path exists) $"herdr: no ($RELOAD) to run once the config changed"
    file-text (xdg config herdr config.toml) (config-text $cfg) --mode 600 --generated --then [$RELOAD]
}

export def link [cfg: record] {
    [
        (config $cfg)
        (link-commands scripts/herdr-open.nu scripts/herdr-fingers.nu)
        (file-copy config/herdr.tmpfiles.conf (xdg config user-tmpfiles.d herdr.conf))
    ]
}

export def theme [cfg: record, wallpaper: string] {
    config $cfg
}
