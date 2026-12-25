use module.nu *
use std/assert

export const meta = {inputs: [/usr/bin/notify-send]}

export def link [cfg: record] {
    let unit = open --raw services/ntfy-notify.service
    assert ($unit | str contains "@DIR@") "ntfy: the unit no longer runs from this checkout"
    if not (owner-unlocked) or not (platform-has homelab) or not (command-exists notify-send) { return [] }
    let token = secret-path keys ntfy-desktop-token
    assert ($token | str contains /configs/secrets/keys/) $"ntfy: ($token) is not encrypted"

    if not (secret-is-plaintext $token) {
        log-warn $"ntfy: no ($token), the forwarder idles until it exists"
    }

    # topics from programming/projects' homelab clone when present, else the committed platforms/homelab.nu
    unit-file services/ntfy-notify.service --values {DIR: $env.PWD} --enable --now
}
