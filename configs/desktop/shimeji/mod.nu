# no other verbs: importing the packs starts the overlay, so packs.nu runs at hyprland login (hyprland_autostart.lua)
use module.nu *

export const meta = {packages: {pacman: [wl_shimeji-git]}}

export def link [cfg: record] {
    [(link-commands scripts/spawn-shimeji.nu) (unit-file services/wl_shimeji.service)]
}
