use module.nu *

export const meta = {packages: {pacman: [ecgen gap gap-packages genius gnuplot r rstudio-desktop-bin sagemath topology-toolkit], nix: [macaulay2]}}

export def link [cfg: record] {
    if not (command-exists rstudio) { return [] }

    json-merge (xdg config rstudio config.json) [(json-set [view showWhatsNew] false)]
}

# rstudio derives its whole ui from the editor theme, so it follows the palette's dark or light mode
export def theme [cfg: record, wallpaper: string] {
    if not (command-exists rstudio) { return [] }
    let light = (palette-load | get --optional light) == "1"
    json-merge (xdg config rstudio rstudio-prefs.json) [(json-set [editor_theme] (if $light { "Tomorrow" } else { "Tomorrow Night" }))]
}
