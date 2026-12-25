use std/assert
use module.nu *
use ../wireguard/mod.nu [wireguard-config-check]

export const meta = {packages: {native: [wireguard-tools]}, volatile: true, secrets: [protonvpn-netns.conf]}

const CONF = "/etc/wireguard/protonvpn-netns.conf"
const LIB = "/usr/local/lib/protonvpn-netns"
const NS_ETC = "/etc/netns/protonvpn"
const UNIT = "protonvpn-netns.service"
const SHIMS = [ani-cli yt-dlp mpv-stream]
const VPN_FORCED = [gallery-dl spotdl nicotine]
const DNS_DEFAULT = "10.2.0.1"

export def link [cfg: record] {
    if $env.FORM_FACTOR? != "wsl" { link-commands scripts/vpn.sh }
}

export def system [cfg: record] {
    # a run without secrets never undoes it; the unit stands in for the config the unprivileged plan cannot read
    let configured = [(system-secret protonvpn-netns.conf) $CONF $"/etc/systemd/system/($UNIT)"] | any { path exists }

    # netns up brings the tunnel up with wg and wg-quick
    if $env.FORM_FACTOR? == "wsl" or not $configured or not (command-exists wg-quick) { return [] }

    let restart = unit-restart $UNIT
    let shims = $SHIMS ++ ($VPN_FORCED | where { $"/usr/bin/($in)" | path exists })

    assert ($SHIMS | all { $in not-in $VPN_FORCED }) "protonvpn-netns: a shim placed twice"
    assert (open --raw config/sudoers | str contains $"NOPASSWD: ($LIB)/run\n") $"protonvpn-netns: sudoers does not name ($LIB)/run"
    # ip netns exec binds /etc/netns/<its name> alone: under another name lookups go to the host's resolver
    let netns = open --raw scripts/netns.nu
    assert ($netns | str contains $'const NS = "($NS_ETC | path basename)"') $"protonvpn-netns: ($NS_ETC) is another namespace's"
    assert ($netns | str contains $'const CONF = "($CONF)"') $"protonvpn-netns: the namespace reads another config than ($CONF)"

    let nsswitch = open --raw /etc/nsswitch.conf
        | str replace --regex --multiline '^hosts:.*$' "hosts: files myhostname dns"

    if $nsswitch !~ '(?m)^hosts:' { error make {msg: "protonvpn-netns: /etc/nsswitch.conf has no hosts line to pin to dns"} }

    [
        (step tunnel)
        (file-copy scripts/netns.nu $"($LIB)/netns" --mode 755 --then $restart)
        (file-copy scripts/run.sh $"($LIB)/run" --mode 755)
        ($shims | each { file-copy scripts/shim.sh $"/usr/local/bin/($in)" --mode 755 })
        # glibc in the namespace asks the tunnel's resolver directly, never resolved over its unix socket (a leak)
        (file-text $"($NS_ETC)/nsswitch.conf" $nsswitch)
        (sudoers-dropin config/sudoers 20-protonvpn-netns)
        (unit-file $"services/($UNIT)" --enable --now --then $restart)
    ]
}

# Writes the tunnel config as data only: hooks would run as root, and a key masked on download (*****) never connects.
export def tunnel []: nothing -> nothing {
    let secret = system-secret protonvpn-netns.conf
    if not ($secret | path exists) { return }

    let text = open --raw $secret

    wireguard-config-check $text "protonvpn-netns: configs/secrets/keys/protonvpn-netns.conf" --private-key

    let dns = $text | lines | parse --regex '^\s*DNS\s*=\s*(?<v>.*)$' | get --optional 0.v | default ""
        | split row "," | str trim | where { $in != "" and not ($in | str contains ":") } | get --optional 0
        | default $DNS_DEFAULT

    if $dns !~ '^\d+(\.\d+){3}$' { error make {msg: $"protonvpn-netns: the tunnel's DNS ($dns) is no address"} }

    mkdir $NS_ETC
    let resolv = $"nameserver ($dns)\n"
    let changed = not ($CONF | path exists) or (open --raw $CONF) != $text
    let resolv_file = $"($NS_ETC)/resolv.conf"

    if not ($resolv_file | path exists) or (open --raw $resolv_file) != $resolv { $resolv | save --force $resolv_file }

    if $changed {
        ^install -Dm600 -o root -g root $secret $CONF
        if (^systemctl cat $UNIT | complete).exit_code == 0 { ^systemctl restart $UNIT }
    }
}
