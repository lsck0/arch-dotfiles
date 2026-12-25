use module.nu *
use scripts/palette.nu [style-json wal-colors-file]
use std/assert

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
}

const STAND_IN = "void"
const STYLE_JSON = "dotfiles/style.json"
# fzf reads its colours at each start, so a theme switch reaches every open shell; fzf exits 2 on a missing file, so
# the variable comes only with the stand-in palette that renders it, and the shells drop it while the file is gone;
# the file's current line is the background on color12, the pair whose 4.5:1 every palette keeps
const FZF_ENV = "FZF_DEFAULT_OPTS_FILE=${XDG_CACHE_HOME:-${HOME}/.cache}/wal/colors-fzf\n"

export def link [cfg: record] {
    let dir = xdg config wallust
    let templates = glob config/templates/**/* --no-dir | each { path relative-to ($env.PWD | path join config) }
    assert ($templates | is-not-empty) "wallust: no template found, a theme switch would recolor nothing"
    assert ($"../../../themes/($STAND_IN).json" | path exists) $"wallust: no theme ($STAND_IN) for a fresh home"
    let watched = open --raw services/dot-theme.path | str contains "=%t/theme.request\n"
    assert $watched "wallust: dot-theme.path waits for another file than wallpaper.nu writes"

    [
        (shell-aliases wallust)
        (file-render config/wallust.toml ($dir | path join wallust.toml) {CACHE: (xdg cache), DATA: (xdg data), PALETTE: $cfg.palette})
        ($templates | each {|t| file-copy ("config" | path join $t) ($dir | path join $t) })
        (files-into ($dir | path join colorschemes) ...(glob ../../../themes/*.json))
        (file-text (xdg config $STYLE_JSON) (style-json) --generated)
        (unit-file services/dot-theme.service)
        (unit-file services/dot-theme.path --enable --now)
        # theme verbs of later modules read colors.json now, before a fresh home's first theme switch
        (if (command-exists wallust) {
            [
                (exec palette-stand-in [wallust cs -q -s ($dir | path join colorschemes $"($STAND_IN).json")] --creates (wal-colors-file))
                (file-text (xdg config environment.d fzf.conf) $FZF_ENV)
            ]
        })
    ]
}
