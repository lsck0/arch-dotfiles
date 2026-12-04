use module.nu *

export const meta = {inputs: [/usr/bin/notify-send]}

export def link [cfg: record] {
    if not (owner-unlocked) or not (platform-has homelab) or (which notify-send | is-empty) { return [] }
    let token = secret-path keys ntfy-desktop-token
    if not (secret-is-plaintext $token) {
        log-warn $"ntfy: no ($token), the forwarder idles until it exists"
    }
    # lab.json comes from programming/projects' homelab clone (private, github login); the forwarder waits for it
    [
        (unit-file services/ntfy-notify.service --values {DIR: $env.PWD} --enable --now)
    ]
}
