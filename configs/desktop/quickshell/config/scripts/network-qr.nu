#!/usr/bin/env -S nu --no-config-file
# the wifi as a WIFI: qr matrix, --meta adds a meta line, --password prints only it; secrets never in argv (/proc)

const HERE = path self | path expand | path dirname
use std/assert
use ($HERE | path join lib shell.nu) [route-device]

# in the order main reads their lines
const FIELDS = [
    802-11-wireless.ssid 802-11-wireless-security.key-mgmt 802-11-wireless-security.psk 802-11-wireless.hidden
    802-11-wireless-security.wep-key0
]

def fail [message: string] {
    assert ($message != "") "network-qr: a failure without a reason"
    print --stderr $message
    exit 1
}

def qr-escape []: string -> string {
    let text = $in
    let escaped = $text | str replace -a '\' '\\' | str replace -a ';' '\;'
        | str replace -a ',' '\,' | str replace -a ':' '\:' | str replace -a '"' '\"'
    assert (($escaped | str length) >= ($text | str length)) "network-qr: escaping lost characters"
    $escaped
}

def main [interface?: string, --meta, --password] {
    let interface = if $interface != null { $interface } else {
        let route_device = route-device
        if $route_device != null and ($"/sys/class/net/($route_device)/wireless" | path exists) {
            $route_device
        } else {
            ^nmcli -t -f DEVICE,TYPE,STATE device status | lines | parse "{device}:{type}:{state}"
                | where type == wifi and ($it.state | str starts-with connected) | get 0?.device
        }
    }

    if $interface == null { fail "No active Wi-Fi connection" }
    assert ($interface =~ '^[^/\s]+$') $"network-qr: ($interface) is no interface name"

    let device = ^nmcli --get-values GENERAL.CON-UUID device show $interface
    let uuid = $device | lines | get 0?

    if $uuid in [null "" "--"] { fail "No active Wi-Fi connection" }

    let fields = ^nmcli --show-secrets --escape no --get-values ($FIELDS | str join ',') connection show uuid $uuid | lines
    let ssid = $fields.0? | default ""
    let key_management = $fields.1? | default ""
    let psk = $fields.2? | default ""
    let wep_key = $fields.4? | default ""

    if ($key_management =~ "eap|ieee8021x") { fail "Enterprise Wi-Fi has no shareable password" }

    let security = if $key_management not-in ["" "none" "owe"] { "WPA" } else if $wep_key != "" { "WEP" } else { "nopass" }
    let secret = match $security { WPA => $psk, WEP => $wep_key, _ => "" }

    if $password {
        if $secret == "" { fail (if $security == "nopass" { "This network has no password" } else { "Could not read the Wi-Fi password" }) }
        print $secret
        return
    }

    if $ssid == "" { fail "Could not read the Wi-Fi name" }
    if $security == "WPA" and $secret == "" { fail "Could not read the Wi-Fi password" }

    assert (($security == nopass) == ($secret == "")) $"network-qr: a ($security) network and its secret disagree"
    let hidden = if ($fields.3? | default no) == "yes" { "H:true;" } else { "" }

    if $meta { print $"meta\t($interface)\t($security)\t($ssid)" }
    let matrix = $"WIFI:T:($security);S:($ssid | qr-escape);P:($secret | qr-escape);($hidden);"
        | ^qrencode --type ASCII --margin 4 --output -
        | lines
        | each { split chars | chunks 2 | each { if "#" in $in { "1" } else { "0" } } | str join }
    let side = $matrix | length
    assert ($side > 0) "network-qr: qrencode drew nothing"
    assert ($matrix | all {|row| ($row | str length) == $side }) $"network-qr: ($side) rows, not all as wide"
    $matrix | to text | print -n
}
