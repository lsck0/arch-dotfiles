# The network state base/networkmanager's dispatchers write and its readers share: the dispatchers (through
# lib/dispatch.nu, by -I) and the checkout's scripts; a script copied out without scripts/lib keeps its own copy.

use state.nu [env-file-load]

# the homelab values the system layer renders for the dispatchers, tor-router and portmaster-bypass
const LAB_ENV = "/etc/NetworkManager/homelab.env"
# the links 70-home-network decided home, one per line
export const HOME_NETWORK = "/run/home-network"
# the links 70-home-network decided trusted, home ones included, one per line
export const TRUSTED_NETWORK = "/run/trusted-network"
# the homelab's wireguard tunnel
export const WG_IFACE = "wg0"

export def lab-env []: nothing -> record { env-file-load $LAB_ENV }

export def lab-nets [lab: record]: nothing -> list<string> {
    $lab.HOMELAB_NETS? | default "" | split row " " | where $it != ""
}
