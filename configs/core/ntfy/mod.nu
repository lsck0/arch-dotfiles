use module.nu *

export const meta = {inputs: [/usr/bin/notify-send]}

const TOKEN = "configs/secrets/keys/ntfy-desktop-token"

export def link [cfg: record] {
    if not (owner-unlocked) or not (platform-has homelab) or (which notify-send | is-empty) { return [] }
    if not (secret-is-plaintext ($env.DOTFILES | path join $TOKEN)) {
        log-warn $"ntfy: no readable ($TOKEN), the forwarder idles until the secrets are unlocked"
    }
    # the homelab checkout whose lab.json names the topics is programming/projects' clone, made with the github login
    # (an anonymous https clone of the private repo dies on git's disabled prompt); until it lands the forwarder waits
    [
        (unit-file services/ntfy-notify.service --values {DIR: $env.PWD} --enable --now)
    ]
}
