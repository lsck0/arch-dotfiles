use module.nu *

# openvpn is kept for manual client use (connecting out over third-party ovpn configs); no module wires it
export const meta = {packages: {pacman: [openvpn wireguard-tools]}, volatile: true}

const CONF = "/etc/wireguard/wg0.conf"
# a file in keys/ or one dir below it (wireguard/pc.conf); no part starts with a dot, so neither .. nor a hidden name
const SECRET_NAME = '^([A-Za-z0-9_-][A-Za-z0-9._-]*/)?[A-Za-z0-9_-][A-Za-z0-9._-]*$'

# Locked secrets: redeclare dot's own unchanged wg0.conf; never take over a hand-made one.
export def system [cfg: record] {
    let name = $env.WIREGUARD? | default ""
    if $name == "" { return [] }

    if not ($name =~ $SECRET_NAME) {
        error make {msg: $"wireguard: '($name)' is not a secrets file name"}
    }

    let secret = system-secret $name
    let text = if ($secret | path exists) { open --raw $secret } else if (placed-unchanged) { open --raw $CONF } else { return [] }

    if not ($text =~ '(?m)^\[Interface\]') or ($text =~ '(?im)^\s*(PreUp|PostUp|PreDown|PostDown|SaveConfig)\s*=') {
        error make {msg: $"wireguard: ($name) is no [Interface] config or carries hooks/SaveConfig, keeping ($CONF)"}
    }

    [(file-text $CONF $text --mode 600)]
}

def placed-unchanged []: nothing -> bool {
    if not ($CONF | path exists) { return false }
    (recorded-hashes | get --optional $CONF) == (open --raw $CONF | hash sha256)
}
