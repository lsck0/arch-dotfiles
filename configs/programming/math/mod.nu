use module.nu *

export const meta = {packages: {pacman: [ecgen gap gap-packages genius gnuplot r rstudio-desktop-bin sagemath topology-toolkit], nix: [macaulay2]}}

export def link [cfg: record] {
    if not (command-exists rstudio) { return [] }

    [
        (json-merge (xdg config rstudio config.json) [(json-set [view showWhatsNew] false)])
        # rstudio derives its whole ui from the editor theme: a dark one turns every pane dark
        (json-merge (xdg config rstudio rstudio-prefs.json) [(json-set [editor_theme] "Tomorrow Night")])
    ]
}
