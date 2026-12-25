use std/assert
use module.nu *

export const meta = {packages: {pacman: [elan-lean lean-tui]}}

const ELAN = "/usr/bin/elan"
const CHANNEL = "nightly"

export def link [cfg: record] {
    if not ($ELAN | path exists) { return [] }
    # elan spells : and / differently in a toolchain's dir name, which the glob below would miss
    assert ($CHANNEL =~ '^[a-z0-9.-]+$') $"elan: the channel ($CHANNEL) never matches its own dir"
    assert (open --raw services/elan-gc.service | str contains $"ExecStart=($ELAN) ") $"elan: the cleanup runs another elan than ($ELAN)"
    let home = $env.ELAN_HOME? | default ($nu.home-dir | path join .elan)
    let installed = glob ($home | path join toolchains $"leanprover--lean4-($CHANNEL)---*") | is-not-empty
    let current = try { open ($home | path join settings.toml) | get default_toolchain } catch { null }

    [
        (exec elan-install [$ELAN toolchain install $CHANNEL] --done=$installed --network)
        (exec elan-default [$ELAN default $CHANNEL] --done=($current == $CHANNEL))
        # the channel floats, so every nightly it moved past stays until collected
        (unit-timer elan-gc.timer "Weekly Lean toolchain cleanup" --service --calendar weekly --delay 1h --enable --now)
    ]
}
