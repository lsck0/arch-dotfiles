use module.nu *
use std/assert

export const meta = {packages: {native: [amdgpu_top lact]}, volatile: true, native_only: [system]}

# the GPUs lactd tunes; on an Intel-only machine, a VM or a headless server it would idle as a root daemon
const VENDORS = [amd nvidia]

# amdgpu_top reads amdgpu alone and panics without it, lact tunes VENDORS: where the GPU is missing their entries hide
export def link [cfg: record] {
    let vendors = gpu-list | get vendor
    # gpu-list's word for a vendor it does not know: lactd would run on any GPU
    assert ("other" not-in $VENDORS) "lact: unknown GPUs count as tunable"
    assert ("amd" in $VENDORS) "lact: hidden where amdgpu_top shows"
    let hide = { desktop-set {NoDisplay: true} }

    [
        (if "amd" not-in $vendors { desktop-override amdgpu_top.desktop $hide })
        (if ($vendors | where $it in $VENDORS | is-empty) { desktop-override io.github.ilya_zlobintsev.LACT.desktop $hide })
    ]
}

export def system [cfg: record] {
    if (gpu-list | where vendor in $VENDORS | is-empty) { return [] }
    let unit = unit-enable lactd.service --now
    assert ($unit.now) "lact: the tuning would wait for the next boot"
    assert ("lact" in $meta.packages.native) "lact: a unit no package here brings"
    $unit
}
