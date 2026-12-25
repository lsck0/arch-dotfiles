use module.nu *
use std/assert

export const meta = {doc: "The VeraCrypt vault ~/sync/vault.hc, mounted at ~/vault", packages: {pacman: [veracrypt]}}

# dot status notes a missing container (doctor.nu, vault)
export def link [cfg: record] {
    let script = open --raw scripts/veracrypt-vault.nu
    assert ($script | str contains "path join sync vault.hc") $"veracrypt: another container than in \"($meta.doc)\""
    assert ($script | str contains "path join vault\n") $"veracrypt: another mountpoint than in \"($meta.doc)\""
    link-commands scripts/veracrypt-vault.nu
}
