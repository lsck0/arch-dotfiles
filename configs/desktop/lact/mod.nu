use module.nu *

export const meta = {packages: {native: [amdgpu_top lact]}, volatile: true, native_only: [system]}

# the GPUs lactd tunes; on an Intel-only machine, a VM or a headless server it would idle as a root daemon
const VENDORS = [amd nvidia]

# amdgpu_top reads amdgpu alone and panics without it, lact tunes VENDORS: where the GPU is missing their entries hide
export def link [cfg: record] {
    let vendors = gpu-list | get vendor
    let hide = { desktop-set {NoDisplay: true} }

    [
        (if "amd" not-in $vendors { desktop-override amdgpu_top.desktop $hide })
        (if ($vendors | where $it in $VENDORS | is-empty) { desktop-override io.github.ilya_zlobintsev.LACT.desktop $hide })
    ]
}

export def system [cfg: record] {
    if (gpu-list | where vendor in $VENDORS | is-empty) { return [] }
    unit-enable lactd.service --now
}
