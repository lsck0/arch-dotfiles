#!/usr/bin/env -S nu --no-config-file --stdin
# The network panel's Wi-Fi: `scan` lists what is in range or saved, `connect` joins one, `forget` deletes its saved
# profiles. connect reads the password on stdin line one, never argv (/proc); an identity on line two marks wpa-eap,
# which gets its own profile

const HERE = path self | path expand | path dirname
use std/assert
use ($HERE | path join ../../../scripts/lib/shell.nu) [dotfiles-repo]

const WIFI_TYPE = "802-11-wireless"
const UUID = '^[0-9a-f-]{36}$'
const RESCAN_SETTLE = 1.5sec
const GITCRYPT_MAGIC = 0x[00 47 49 54 43 52 59 50 54]
const CA_BUNDLE = "/etc/ssl/certs/ca-certificates.crt"
# where the login server is not named after the realm, or has a private ca: from the realm's profile on cat.eduroam.org
# (idp 5792 and 5055, 2027-01-02); base/networkmanager installs the ca
const GWDG_LOGIN = {server: "eduroam.gwdg.de", ca: "/etc/NetworkManager/certs/gwdg-eduroam-ca.pem"}
const REALM_LOGINS = {"uni-goettingen.de": $GWDG_LOGIN, "gwdg.de": $GWDG_LOGIN}

# NM's saved wifi profiles with their ssid; by uuid, as a profile's name need not be its ssid.
def wifi-profiles []: nothing -> table<uuid: string, ssid: string> {
    ^nmcli -g TYPE,UUID connection show
        | lines
        | where $it starts-with $"($WIFI_TYPE):"
        | each {|row|
            let uuid = $row | split row ":" | last
            assert ($uuid =~ $UUID) $"wifi-profiles: ($row | to nuon) holds no uuid"
            # unescaped (-g escapes ':' and '\'), and only the newline trimmed: an ssid may start or end with a space
            {uuid: $uuid, ssid: (^nmcli --escape no -g $"($WIFI_TYPE).ssid" connection show uuid $uuid | str trim --right --char "\n")}
        }
}

# A locked git-crypt secret opens as its \0GITCRYPT header; never parse one as a password file.
def secret-is-plaintext [file: path]: nothing -> bool {
    assert (($file | path type) == file) $"secret-is-plaintext: no file ($file), and no answer is not a yes"
    (open --raw $file | first ($GITCRYPT_MAGIC | bytes length) | into binary) != $GITCRYPT_MAGIC
}

# The uuid of the saved profile for ssid, null without one.
def profile-uuid [ssid: string]: nothing -> any {
    assert ($ssid != "") "profile-uuid: a profile without an ssid would match"
    wifi-profiles | where ssid == $ssid | get 0?.uuid
}

# The radius server a realm logs in at, the ca it is checked against and the outer identity shown to the visited network;
# a subdomain (stud.uni-goettingen.de) logs in at its parent's.
def realm-login [realm: string]: nothing -> record<server: string, ca: string, anonymous: string> {
    assert ($realm != "") "realm-login: without a realm any server with a public certificate would do"
    let known = $REALM_LOGINS | columns | where {|r| $realm == $r or ($realm | str ends-with $".($r)") } | get --optional 0
    if $known == null { return {server: $realm, ca: $CA_BUNDLE, anonymous: $"anonymous@($realm)"} }
    let login = $REALM_LOGINS | get $known
    assert ($login.ca != $CA_BUNDLE or $login.server != $realm) $"realm-login: the entry of ($known) says nothing new"
    $login | insert anonymous $"wifi@($known)"
}

# eduroam: peap/mschapv2, the radius cert checked against a ca and a name (no evil twin), anonymous outer identity
def connect-enterprise [ssid: string, identity: string, password: string]: nothing -> nothing {
    let realm = $identity | split row "@" | get --optional 1 | default "" | str lowercase
    if $realm == "" { error make {msg: $"wifi: ($ssid) wants an identity as user@realm"} }
    let login = realm-login $realm
    if not ($login.ca | path exists) {
        error make {msg: $"wifi: no ($login.ca) to check ($login.server) against, dot apply --system installs it"}
    }
    let eap = [
        wifi-sec.key-mgmt wpa-eap
        802-1x.eap peap 802-1x.phase2-auth mschapv2
        802-1x.identity $identity 802-1x.anonymous-identity $login.anonymous
        802-1x.ca-cert $login.ca 802-1x.domain-suffix-match $login.server
        802-1x.password-flags 0
    ]
    assert (($eap | length) mod 2 == 0) $"connect-enterprise: ($eap | length) words are no property and value pairs"
    assert ($login.server != "") $"connect-enterprise: no server name, any access point could pose as ($ssid)"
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
    assert ($uuid =~ $UUID) $"connect-enterprise: ($uuid) is no uuid"

    # nmcli answers NM's secret request from passwd-file on stdin; system-owned flags (0) make NM keep it like a psk
    $"802-1x.password:($password)\n" | ^nmcli connection up uuid $uuid passwd-file /dev/stdin
}

def main [] {}

def "main scan" [--rescan] {
    if $rescan {
        # refused while the last scan is recent, whose results the list then shows
        ^nmcli dev wifi rescan | complete | ignore
        sleep $RESCAN_SETTLE
    }

    # a profile's ssid connects with the saved secret, no password asked
    let known = wifi-profiles | get ssid
    # ssid last and unescaped, so colons in it stay part of it
    let networks = ^nmcli -t -e no -f ACTIVE,SIGNAL,SECURITY,SSID dev wifi list
        | lines
        | parse -r '^(?<active>[^:]*):(?<signal>[^:]*):(?<security>[^:]*):(?<ssid>.*)$'
        | where ssid != ""
        | each {|n| {
            active: ($n.active == yes)
            ssid: $n.ssid
            signal: ($n.signal | into int)
            secure: ($n.security not-in ["" "--"])
            # wpa-eap (eduroam): asks for an identity next to the password
            enterprise: ($n.security =~ "802\\.1X")
            known: ($n.ssid in $known)
            near: true
        } }
        | sort-by --reverse active signal
        | uniq-by ssid
    # a saved network out of range has no row of nmcli's, and could not be forgotten
    let away = $known | uniq | where $it not-in ($networks | each { $in.ssid })
        | each {|ssid| {active: false ssid: $ssid signal: 0 secure: false enterprise: false known: true near: false} }
    assert ($networks | all {|n| $n.signal in 0..100 }) $"scan: a signal that is no percent: ($networks | get signal | to nuon)"
    assert ($networks | all {|n| $n.secure or not $n.enterprise }) "scan: a network that asks for an identity and is open"
    $networks ++ $away | to json -r | print
}

# every profile of the ssid, a second one would keep it saved; --wrapped and `--` as in connect
def --wrapped "main forget" [...words] {
    let ssid = $words | skip (if ($words | get --optional 0) == "--" { 1 } else { 0 }) | get 0 | into string
    assert ($ssid != "") "forget: no ssid"
    let uuids = wifi-profiles | where ssid == $ssid | get uuid
    if ($uuids | is-empty) { error make {msg: $"wifi: ($ssid) is not saved"} }
    assert ($uuids | all { $in =~ $UUID }) $"forget: ($uuids | to nuon) names more than profiles"
    for uuid in $uuids { ^nmcli connection delete uuid $uuid }
}

# --wrapped: a typed main evals an ssid like `--x=(cmd)` after `--` as nu code; the caller ends the flags with `--`
def --wrapped "main connect" [...words] {
    let input = $in | default "" | lines
    let ssid = $words | skip (if ($words | get --optional 0) == "--" { 1 } else { 0 }) | get 0 | into string
    assert ($ssid != "") "connect: no ssid"
    assert (($input | length) <= 2) $"connect: ($input | length) lines, want a password and an identity at most"
    let typed = $input | get 0? | default ""
    let identity = $input | get 1? | default "" | str trim
    if $identity != "" { return (connect-enterprise $ssid $identity $typed) }

    let secrets_wifi = dotfiles-repo | path join configs secrets keys wifi
    let saved = if $typed == "" and ($secrets_wifi | path exists) and (secret-is-plaintext $secrets_wifi) and (profile-uuid $ssid) == null {
        try {
            open --raw $secrets_wifi | decode utf-8 | lines | parse "{ssid}\t{password}"
                | where ssid == $ssid and password != "" | get password.0?
        } catch { null }
    }
    let password = $saved | default $typed
    assert ($saved == null or $typed == "") "connect: a stored password over the typed one"
    assert ($saved == null or $saved != "") "connect: an empty stored password"

    if $password == "" {
        ^nmcli dev wifi connect $ssid
    } else {
        $"($password)\n" | ^nmcli --ask dev wifi connect $ssid
    }

    # a saved network is home: the hardware mac keeps the dhcp reservation; by uuid, as profile names can clash
    if $saved != null {
        let uuid = profile-uuid $ssid
        assert ($uuid != null) $"connect: connected to ($ssid) without a profile"
        ^nmcli connection modify uuid $uuid $"($WIFI_TYPE).cloned-mac-address" permanent ipv6.method auto
        ^nmcli connection up uuid $uuid
    }
}
