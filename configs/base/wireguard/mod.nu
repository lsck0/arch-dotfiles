use std/assert
use module.nu *

# openvpn is kept for manual client use (connecting out over third-party ovpn configs); no module wires it
export const meta = {packages: {pacman: [openvpn wireguard-tools]}, volatile: true}

const CONF = "/etc/wireguard/wg0.conf"
# a file in keys/ or one dir below it (wireguard/pc.conf); no part starts with a dot, so neither .. nor a hidden name
const SECRET_NAME = '^([A-Za-z0-9_-][A-Za-z0-9._-]*/)?[A-Za-z0-9_-][A-Za-z0-9._-]*$'
const HOOKS = '(?im)^\s*(PreUp|PostUp|PreDown|PostDown|SaveConfig)\s*='
const PRIVATE_KEY = '^\s*PrivateKey\s*=\s*[A-Za-z0-9+/]{43}=\s*$'

# Fails unless text is an [Interface] config without hooks or SaveConfig; --private-key: with a real PrivateKey too.
export def wireguard-config-check [text: string, name: string, --private-key]: nothing -> nothing {
    assert ($name != "") "wireguard-config-check: a refusal would name no file"
    assert ($text !~ '^/\S+$') $"wireguard-config-check: ($text) is a path, not a config"
    let key_real = not $private_key or ($text | lines | any { $in =~ $PRIVATE_KEY })

    if not ($text =~ '(?m)^\[Interface\]') or ($text =~ $HOOKS) or not $key_real {
        let what = if $private_key { "wireguard config with a real PrivateKey" } else { "[Interface] config" }
        error make {msg: $"($name) is no ($what) or carries hooks/SaveConfig"}
    }
}

# Locked secrets: redeclare dot's own unchanged wg0.conf; never take over a hand-made one.
export def system [cfg: record] {
    let name = $env.WIREGUARD? | default ""
    if $name == "" { return [] }

    if not ($name =~ $SECRET_NAME) {
        error make {msg: $"wireguard: '($name)' is not a secrets file name"}
    }

    let secret = system-secret $name
    assert (($secret | path basename) == ($name | path basename)) $"wireguard: ($secret) is not ($name)"
    let text = if ($secret | path exists) { open --raw $secret } else if (placed-unchanged) { open --raw $CONF } else { return [] }

    wireguard-config-check $text $"wireguard \(keeping ($CONF)\): ($name)"

    [(file-text $CONF $text --mode 600)]
}

def placed-unchanged []: nothing -> bool {
    if not ($CONF | path exists) { return false }
    let recorded = recorded-hashes | get --optional $CONF
    assert ($recorded == null or $recorded =~ '^[0-9a-f]{64}$') $"placed-unchanged: ($recorded) is no sha256, wg0 would be dropped"
    $recorded == (open --raw $CONF | hash sha256)
}
