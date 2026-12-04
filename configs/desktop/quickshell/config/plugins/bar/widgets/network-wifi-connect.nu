#!/usr/bin/env -S nu --no-config-file --stdin
# password on stdin line one, never argv (/proc); an identity on line two marks wpa-eap, which gets its own profile

const HERE = path self | path expand | path dirname
use ($HERE | path join network-wifi-profiles.nu) [WIFI_TYPE wifi-profiles]
use ($HERE | path join ../../../scripts/lib/shell.nu) [dotfiles-repo]

const GITCRYPT_MAGIC = 0x[00 47 49 54 43 52 59 50 54]
const CA_BUNDLE = "/etc/ssl/certs/ca-certificates.crt"

# A locked git-crypt secret opens as its \0GITCRYPT header; never parse one as a password file.
def secret-is-plaintext [file: path]: nothing -> bool {
    (open --raw $file | first ($GITCRYPT_MAGIC | bytes length) | into binary) != $GITCRYPT_MAGIC
}

# The uuid of the saved profile for ssid, null without one.
def profile-uuid [ssid: string]: nothing -> any {
    wifi-profiles | where ssid == $ssid | get 0?.uuid
}

# eduroam: peap/mschapv2, radius cert checked against the system cas (no evil twin), anonymous outer identity
def connect-enterprise [ssid: string, identity: string, password: string]: nothing -> nothing {
    let realm = $identity | split row "@" | get --optional 1 | default ""
    if $realm == "" { error make {msg: $"wifi: ($ssid) wants an identity as user@realm"} }
    let eap = [
        wifi-sec.key-mgmt wpa-eap
        802-1x.eap peap 802-1x.phase2-auth mschapv2
        802-1x.identity $identity 802-1x.anonymous-identity $"anonymous@($realm)"
        802-1x.ca-cert $CA_BUNDLE 802-1x.domain-suffix-match $realm
        802-1x.password-flags 0
    ]
    # a saved profile takes the identity typed now: a corrected one (and its realm) would else be ignored
    let saved = profile-uuid $ssid
    let uuid = if $saved == null {
        # "Connection '<name>' (<uuid>) successfully added."
        ^nmcli connection add type wifi con-name $ssid ssid $ssid ...$eap
            | parse --regex '\((?<uuid>[0-9a-f-]{36})\)' | get --optional uuid.0
    } else {
        ^nmcli connection modify uuid $saved ...$eap
        $saved
    }
    if $uuid == null { error make {msg: $"wifi: no profile for ($ssid) after adding one"} }
    # nmcli answers NM's secret request from passwd-file on stdin; system-owned flags (0) make NM keep it like a psk
    $"802-1x.password:($password)\n" | ^nmcli connection up uuid $uuid passwd-file /dev/stdin
}

def main [ssid: string] {
    let input = $in | default "" | lines
    let typed = $input | get 0? | default ""
    let identity = $input | get 1? | default "" | str trim
    if $identity != "" { return (connect-enterprise $ssid $identity $typed) }

    let secrets_wifi = dotfiles-repo | path join configs secrets keys wifi
    let saved = if $typed == "" and ($secrets_wifi | path exists) and (secret-is-plaintext $secrets_wifi) and (profile-uuid $ssid) == null {
        try { open --raw $secrets_wifi | decode utf-8 | lines | parse "{ssid}\t{password}" | where ssid == $ssid and password != "" | get password.0? } catch { null }
    }
    let password = $saved | default $typed

    if $password == "" {
        ^nmcli dev wifi connect $ssid
    } else {
        $"($password)\n" | ^nmcli --ask dev wifi connect $ssid
    }

    # a saved network is home: the hardware mac keeps the dhcp reservation; by uuid, as profile names can clash
    if $saved != null {
        let uuid = profile-uuid $ssid
        ^nmcli connection modify uuid $uuid $"($WIFI_TYPE).cloned-mac-address" permanent ipv6.method auto
        ^nmcli connection up uuid $uuid
    }
}
