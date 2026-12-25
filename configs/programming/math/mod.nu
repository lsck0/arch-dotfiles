use std/assert
use module.nu *

export const meta = {packages: {pacman: [ecgen gap gap-packages genius gnuplot r rstudio-desktop-bin sagemath topology-toolkit], nix: [macaulay2]}}

export def link [cfg: record] {
    if not (command-exists rstudio) { return [] }
    assert ("rstudio-desktop-bin" in $meta.packages.pacman) "math: this configures an rstudio it does not install"
    assert ("r" in $meta.packages.pacman) "math: rstudio stops at a dialog without r"

    json-merge (xdg config rstudio config.json) [(json-set [view showWhatsNew] false)]
}

# rstudio derives its whole ui from the editor theme, so it follows the palette's dark or light mode
export def theme [cfg: record, wallpaper: string] {
    if not (command-exists rstudio) { return [] }
    let light = palette-load | get --optional light
    assert ($light in [null "0" "1"]) $"math: light is ($light), every other value reads as dark"
    let prefs = json-merge (xdg config rstudio rstudio-prefs.json) [
        (json-set [editor_theme] (if $light == "1" { "Tomorrow" } else { "Tomorrow Night" }))
    ]
    assert equal $prefs.kind json "math: a theme switch would replace the preferences rstudio writes"
    $prefs
}
