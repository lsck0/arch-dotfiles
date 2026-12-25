# The network state base/networkmanager's dispatchers write and its readers share: the dispatchers (through
# lib/dispatch.nu, by -I) and the checkout's scripts; a script copied out without scripts/lib keeps its own copy.

use state.nu [env-file-load]
use std/assert

# the homelab values the system layer renders for the dispatchers, tor-router and portmaster-bypass
const LAB_ENV = "/etc/NetworkManager/homelab.env"
# the links 70-home-network decided home, one per line
export const HOME_NETWORK = "/run/home-network"
# the links 70-home-network decided trusted, home ones included, one per line
export const TRUSTED_NETWORK = "/run/trusted-network"
# the homelab's wireguard tunnel
export const WG_IFACE = "wg0"
# the kernel's IFNAMSIZ, less its final nul
const IFACE_LENGTH_MAX = 15

export def lab-env []: nothing -> record {
    # one file for both would call every trusted network home
    assert ($HOME_NETWORK != $TRUSTED_NETWORK) $"home and trusted links share ($HOME_NETWORK)"
    assert (($WG_IFACE | str length) <= $IFACE_LENGTH_MAX) $"the kernel takes no interface named ($WG_IFACE)"
    env-file-load $LAB_ENV
}

export def lab-nets [lab: record]: nothing -> list<string> {
    let nets = $lab.HOMELAB_NETS? | default "" | split row " " | where $it != ""
    assert ($nets | all { $in =~ '^[0-9a-f.:]+/\d+$' }) $"lab-nets: ip route takes no ($nets | str join ' ')"
    # its unreachable route would cut the machine off
    assert ($nets | all { $in !~ '/0$' }) $"lab-nets: a lab net is the whole internet: ($nets | str join ' ')"
    $nets
}
