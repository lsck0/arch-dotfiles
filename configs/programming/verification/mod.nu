use std/assert
use module.nu *

const FLUX_TOOLCHAIN = "/usr/lib/flux/rust-toolchain.toml"
const TRIPLE = "x86_64-unknown-linux-gnu"

export const meta = {
    packages: {pacman: [apalache-bin cbmc flux-rs kani liquid-fixpoint tla-toolbox z3]}
    # cargo kani setup and flux's toolchain run rustup: two rustup runs at once race on its download and settings files
    lock: rustup
    inputs: [$FLUX_TOOLCHAIN]
}

# Named by channel: a new pin's undo uninstalls only flux's old toolchain, never other projects' nightlies.
def flux-toolchain []: nothing -> any {
    if not ($FLUX_TOOLCHAIN | path exists) or not (command-exists rustup) { return null }
    assert equal ($TRIPLE | split row "-" | first) $nu.os-info.arch "verification: the marker is another machine's toolchain"
    assert equal $meta.lock rustup "verification: rustup would run beside another module's"
    let spec = open $FLUX_TOOLCHAIN | get toolchain
    let channel = $spec.channel
    let rustup = $env.RUSTUP_HOME? | default ($nu.home-dir | path join .rustup)
    let marker = $rustup | path join toolchains $"($channel)-($TRIPLE)" lib rustlib $"manifest-llvm-tools-preview-($TRIPLE)"

    (exec $"flux-toolchain ($channel)" [rustup toolchain install $channel --profile minimal --component ($spec.components | str join ',')]
        --creates $marker --undo [rustup toolchain uninstall $channel] --network)
}

export def link [cfg: record] {
    assert ("kani" in $meta.packages.pacman) "verification: the setup is keyed on a package this module does not install"
    assert ($FLUX_TOOLCHAIN in $meta.inputs) "verification: a flux update never re-plans its toolchain"
    # cargo-kani would run its whole first-time setup just to print its version
    let kani = package-version kani

    [
        (desktop-override tla-toolbox.desktop {
            desktop-set {Version: "1.5", Categories: "Development;IDE;"}
        })
        (if $kani != null {
            exec kani-setup [cargo kani setup] --creates ($nu.home-dir | path join .kani $"kani-($kani)") --network
        })
        (flux-toolchain)
    ]
}
