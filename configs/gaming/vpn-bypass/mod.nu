use module.nu *
use std/assert
use ../../base/networkmanager/scripts/lib/dispatch.nu [VPN_IFACE]
use scripts/games-route.nu [GAME_MARK links-physical]

export const meta = {native_only: [system]}

const DISPATCHER = "/etc/NetworkManager/dispatcher.d/86-games-route"
const UNIT = "games-bypass.service"
const GROUP = "vpn-bypass"

export def system [cfg: record] {
    if not (command-exists nft) { return [] }
    let reload = unit-restart $UNIT --reload

    let rules = open --raw config/games-bypass.nft
    let marked = '(?m)^define game_mark = ' + $GAME_MARK + '$'
    assert ($rules =~ $marked) $"system: games-route looks up ($GAME_MARK), the ruleset sets another mark"
    assert (open --raw scripts/games-run.sh | str contains $"--regid=($GROUP) ") $"system: games-run does not run in ($GROUP)"
    assert (($DISPATCHER | path basename) > "50-") $"system: ($DISPATCHER) runs before the home network is known"
    [
        (group-system $GROUP)
        # no members: newgrp would hand a member the bypass without asking; games-run asks for the key
        (group-members-remove $GROUP)
        (file-render config/games-bypass.nft /etc/nftables.d/games-bypass.nft {VPN_IFACE: $VPN_IFACE} --then $reload)
        (file-copy scripts/games-run.sh /usr/local/bin/games-run --mode 755)
        (file-copy config/dev.lsck0.vpn-bypass.policy /usr/share/polkit-1/actions/dev.lsck0.vpn-bypass.policy)
        (unit-file $"services/($UNIT)" --enable --then $reload)
        # in name order after home-network and homelab-routes
        (if ("/etc/NetworkManager/dispatcher.d" | path exists) {
            [(file-copy scripts/games-route.nu $DISPATCHER --mode 755) (step nudge)]
        })
    ]
}

export def nudge []: nothing -> nothing {
    if not (unit-active NetworkManager.service) { return }
    let links = links-physical
    assert ($VPN_IFACE not-in $links) $"nudge: ($VPN_IFACE) is no physical link"
    for link in $links { ^$DISPATCHER $link up }
}
