use module.nu *

# whisper-cpp and its model come from programming/nvim; no dep, since desktop applies before programming
export const meta = {packages: {pacman: [wtype]}}

export def link [cfg: record] {
    link-commands scripts/dictate.nu
}
