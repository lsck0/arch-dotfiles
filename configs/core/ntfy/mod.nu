use module.nu *

export const meta = {inputs: [/usr/bin/notify-send]}

export def link [cfg: record] {
    if not (owner-unlocked) or not (platform-has homelab) or (which notify-send | is-empty) { return [] }
    let token = secret-path keys ntfy-desktop-token

    if not (secret-is-plaintext $token) {
        log-warn $"ntfy: no ($token), the forwarder idles until it exists"
    }

    # topics from programming/projects' homelab clone when present, else the committed platforms/homelab.nu
    [
        (unit-file services/ntfy-notify.service --values {DIR: $env.PWD} --enable --now)
    ]
}
