# no other verbs: importing the packs starts the overlay, so packs.nu runs at hyprland login (hyprland_autostart.lua)
use module.nu *
use std/assert

export const meta = {packages: {pacman: [wl_shimeji-git]}}

export def link [cfg: record] {
    let unit = open --raw services/wl_shimeji.service
    assert ($unit !~ '(?m)^Restart=never') "shimeji: systemd knows no Restart=never, the reason for this unit"
    assert ($unit | str contains "\nExecStart=/usr/bin/shimeji-overlayd\n") "shimeji: the unit starts another program"
    [(link-commands scripts/spawn-shimeji.nu) (unit-file services/wl_shimeji.service)]
}
