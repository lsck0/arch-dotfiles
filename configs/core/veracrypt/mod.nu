use module.nu *

export const meta = {packages: {pacman: [veracrypt]}}

# dot status notes a missing container (doctor.nu, vault)
export def link [cfg: record] {
    link-commands scripts/veracrypt-vault.nu
}
