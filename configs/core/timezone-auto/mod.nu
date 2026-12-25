use module.nu *
use std/assert

# WSL takes its zone from Windows
export const meta = {native_only: [link system]}

const NM_DISPATCHER_DIR = "/etc/NetworkManager/dispatcher.d"
# timezone-auto.nu's and nm-dispatcher.nu's ANY_NETWORK: present, the lookup also runs off a trusted network
const ANY_NETWORK = "/etc/NetworkManager/timezone-auto-any-network"

export const options = {
    any_network: {
        type: bool
        default: false
        doc: ("Look the timezone up on any network, not only a trusted one (base/networkmanager's home or trusted "
            + "gateways), naming this machine's address to ipinfo.io there; a VPN or tor route still skips it")
        label: "Any network"
    }
}

export def link [cfg: record] {
    let unit = open --raw services/timezone-auto.service
    assert ($unit | str contains "ExecStart=@DIR@/scripts/timezone-auto.nu apply") "timezone-auto: the timer runs another script than this module's"
    assert not ($unit | str contains "[Install]") "timezone-auto: the timer starts it, an enabled service would run twice"
    (unit-timer timezone-auto.timer "Check the system timezone after boot" --service --values {DIR: $env.PWD}
        --startup 2min --accuracy 5min --enable --now)
}

export def system [cfg: record] {
    # each reads the path on its own: the dispatcher's copy has no repo beside it
    for script in [nm-dispatcher.nu timezone-auto.nu] {
        let text = open --raw ("scripts" | path join $script)
        assert ($text | str contains $"const ANY_NETWORK = \"($ANY_NETWORK)\"") $"timezone-auto: ($script) looks for any_network elsewhere"
    }
    let rules = open --raw config/49-timezone-auto.rules
    assert ($rules | str contains "org.freedesktop.timedate1.set-timezone") "timezone-auto: nothing lets the login set the zone"
    [
        (polkit-rules config/49-timezone-auto.rules)
        (if ($NM_DISPATCHER_DIR | path exists) {
            [
                (if $cfg.any_network { file-text $ANY_NETWORK "" })
                (file-copy scripts/nm-dispatcher.nu ($NM_DISPATCHER_DIR | path join 85-timezone-auto) --mode 755)
            ]
        })
    ]
}
