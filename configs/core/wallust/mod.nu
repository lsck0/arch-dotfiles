use module.nu *
use scripts/palette.nu [style-json wal-colors-file]

export const meta = {
    deps: [base/essentials core/cli]
    packages: {pacman: [imagemagick wallust-git]}
}

export const options = {
    palette: {
        type: string
        default: salience
        doc: "wallust palette that picks the colours from a wallpaper"
        label: "Palette"
        choices: [salience ansi kmeans]
        scope: user
    }
    opacity_boost: {
        type: float
        default: 0.1
        doc: ("Raises every translucent surface's opacity by this much: the shell, terminals, the browsers' chrome and "
            + "the apps Hyprland fades whole; 0 is the lowest opacity that keeps each surface's contrast")
        label: "Opacity boost"
        min: 0.0
        max: 0.4
        step: 0.01
        scope: user
    }
}

const STAND_IN = "void"
const STYLE_JSON = "dotfiles/style.json"

export def link [cfg: record] {
    let dir = xdg config wallust
    let templates = glob config/templates/**/* --no-dir | each { path relative-to ($env.PWD | path join config) }

    [
        (shell-aliases wallust)
        (file-render config/wallust.toml ($dir | path join wallust.toml) {CACHE: (xdg cache), DATA: (xdg data), PALETTE: $cfg.palette})
        ($templates | each {|t| file-copy ("config" | path join $t) ($dir | path join $t) })
        (files-into ($dir | path join colorschemes) ...(glob ../../../themes/*.json))
        (file-text (xdg config $STYLE_JSON) (style-json) --generated)
        (unit-file services/dot-theme.service)
        (unit-file services/dot-theme.path --enable --now)
        # theme verbs of later modules read colors.json now, before a fresh home's first theme switch
        (if (which wallust | is-not-empty) {
            exec palette-stand-in [wallust cs -q -s ($dir | path join colorschemes $"($STAND_IN).json")] --creates (wal-colors-file)
        })
    ]
}
