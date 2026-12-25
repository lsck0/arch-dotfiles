use std/assert
use module.nu *
use ../boot/scripts/boot.nu [sbctl-quiet sbctl-ready]

# volatile: sign waits for sbctl's own keys, which a later run may create
export const meta = {packages: {native: [fwupd]}, volatile: true, native_only: [system]}

const FWUPD_EFI = "/usr/lib/fwupd/efi/fwupdx64.efi"

export def system [cfg: record] {
    assert ($meta.volatile) "fwupd: a settled module never signs once sbctl gets its keys"
    # its default fetches metadata and firmware from peers on the lan
    assert ("P2pPolicy=nothing" in (file-lines config/fwupd.conf)) "fwupd: fwupd.conf lets it serve the network"
    [
        (file-copy config/fwupd.conf /etc/fwupd/fwupd.conf --mode 640 --then (unit-restart fwupd.service --if-running))
        (unit-enable fwupd-refresh.timer --now)
        (if ($FWUPD_EFI | path exists) { step sign })
    ]
}

# Signs the fwupd efi binary into sbctl's list, so sbctl's pacman hook re-signs it on every fwupd upgrade.
export def sign []: nothing -> nothing {
    # fwupd looks for <name>.efi.signed beside the binary when secure boot is on
    assert ($FWUPD_EFI | str ends-with ".efi") $"fwupd: ($FWUPD_EFI).signed is nothing fwupd looks for"
    if not (sbctl-ready) { return }
    sbctl-quiet sign -s -o $"($FWUPD_EFI).signed" $FWUPD_EFI
    if not ($"($FWUPD_EFI).signed" | path exists) { error make {msg: $"fwupd: sbctl signed ($FWUPD_EFI) but wrote no .signed"} }
}
