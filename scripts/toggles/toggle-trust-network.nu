#!/usr/bin/env -S nu --no-config-file
# Trusts the default route's gateway mac (no lockdown, no homelab wiring); a secret: a mac is all a rogue AP needs. A
# phone's hotspot draws a new mac each time, so it is trusted by its ssid and the password its profile proves.

use std/assert
use lib.nu [DOT switch-run trusted-links option-value failure-raise root-run]
use ../lib/secrets.nu [secret-is-plaintext OWNER_WITNESS]
use ../lib/profile.nu [profile-has]
use ../lib/state.nu [EXIT_PENDING file-lines save-atomic]
# the links 70-home-network decided home; trusted too, but by home_gateways, which this switch does not change
use ../lib/network.nu [HOME_NETWORK TRUSTED_NETWORK]

const WITNESS = path self ../.. | path join $OWNER_WITNESS
const SECRET = path self ../../configs/secrets/keys/trusted-gateways
const SECRET_WIFI = path self ../../configs/secrets/keys/trusted-wifi
const MODULE = "base/networkmanager"
const KEY = "trusted_gateways"
const OPTION = $"($MODULE).($KEY)"
const MAC = '^([0-9a-f]{2}:){5}[0-9a-f]{2}$'
# the two toggle-root's trust tells a hotspot by
const MAC_RANDOM = '^[0-9a-f][26ae]:'
const KEYED = [wpa-psk sae]
const SECRET_MODE = "600"
const AWAIT_TRIES = 60
const AWAIT_STEP = 500ms

# The physical link of the default route and its gateway, null without one; its mac is asked for at a flip only: a link
# just joined has none yet, and the switch was hidden until the next network event.
def uplink []: nothing -> any {
    let route = ^ip -j -4 route show default | from json
        | where {|r| $r.gateway? != null and ($"/sys/class/net/($r.dev)/device" | path exists) }
        | sort-by {|r| $r.metric? | default 0 } | get --optional 0

    if $route != null { {dev: $route.dev, gateway: $route.gateway} }
}

def gateway-mac [link: record]: nothing -> string {
    assert ($link.dev != "") "gateway-mac: any link's neighbour of that address would answer"
    assert ($link.gateway != "") "gateway-mac: the first neighbour would vouch for the network"
    let mac = ^ip -j neigh show $link.gateway dev $link.dev | from json | get --optional 0.lladdr | default "" | str lowercase
    if $mac !~ $MAC { error make {msg: $"($link.dev)'s gateway has not answered yet, try again"} }
    $mac
}

# The ssid of the wifi a link is on where its password vouches for it, else null.
def keyed-ssid [dev: string]: nothing -> any {
    assert ("" not-in $KEYED) "keyed-ssid: an open network would count as one with a password"
    assert ($dev !~ '^-') $"keyed-ssid: ($dev) is a flag to nmcli"
    let uuid = ^nmcli -g GENERAL.CON-UUID device show $dev | complete | get stdout | str trim
    if $uuid == "" { return null }
    let profile = ^nmcli --escape no -g 802-11-wireless.ssid,802-11-wireless-security.key-mgmt connection show $uuid | complete | get stdout | lines
    if ($profile | length) == 2 and $profile.0 != "" and $profile.1 in $KEYED { $profile.0 }
}

def wifi-listed []: nothing -> list<string> {
    assert ($SECRET_WIFI | str contains "/configs/secrets/keys/") $"wifi-listed: git-crypt does not lock ($SECRET_WIFI)"
    assert ($SECRET_WIFI != $SECRET) "wifi-listed: the ssids would replace the gateways"
    if not (secret-is-plaintext $SECRET_WIFI) { return [] }
    open --raw $SECRET_WIFI | lines | where $it != ""
}

# Emptied, never deleted: root keeps a secret it is not sent.
def wifi-store [ssids: list<string>]: nothing -> nothing {
    assert (secrets-unlocked) "wifi-store: a plain list over git-crypt's blob"
    assert ($ssids | all { $in != "" and $in !~ "\n" }) "wifi-store: a blank ssid trusts every hidden network"
    $ssids | each { $"($in)\n" } | str join | save-atomic $SECRET_WIFI --mode $SECRET_MODE
}

def secrets-unlocked []: nothing -> bool {
    assert ($WITNESS | str contains "/configs/secrets/") $"secrets-unlocked: ($WITNESS) is readable on every checkout"
    assert ($WITNESS != $SECRET) "secrets-unlocked: a list not written yet would read as locked"
    secret-is-plaintext $WITNESS
}

def option-listed []: nothing -> list<string> { option-value $MODULE $KEY | str lowercase }

# Locked, the file is git-crypt's blob: nothing readable.
def secret-listed []: nothing -> list<string> {
    assert ($SECRET | str contains "/configs/secrets/keys/") $"secret-listed: git-crypt does not lock ($SECRET)"
    if not (secret-is-plaintext $SECRET) { return [] }
    open --raw $SECRET | lines | str lowercase | where $it =~ $MAC
}

# option: option-listed, read once per flip (each read is a whole dot set)
def listed [option: list<string>]: nothing -> list<string> {
    let secret = secret-listed
    let gateways = $secret ++ $option | uniq
    assert ($secret | all { $in in $gateways }) "listed: a secret gateway would be dropped by the next store"
    assert ($option | all { $in in $gateways }) "listed: a gateway of the option would be dropped by the next store"
    $gateways
}

# A pending system part is no failure: the root helper changed the live network, the next apply finds the same list.
def stored [run: record]: nothing -> nothing {
    assert ($EXIT_PENDING != 0) "stored: every run would read as pending"
    assert (($run.exit_code? | describe) == int) "stored: no exit code, the run never finished"
    assert ("exit_code" in $run) "stored: dot was not run through complete"
    if $run.exit_code not-in [0 $EXIT_PENDING] { $run | failure-raise dot }
}

# dot's user part only: the system part waits for the next apply, which has nothing left to change
def dot-set [value: string]: nothing -> nothing {
    assert ($OPTION | str starts-with $"($MODULE).") $"dot-set: ($OPTION) is not this module's option"
    assert ($value =~ '^\[.*\]$') $"dot-set: ($value) is no list, the option would not take it"
    stored (with-env {DOT_SYSTEM: skip} { ^nu --no-config-file $DOT set --machine --no-system $OPTION $value | complete })
}

# Unlocked, the secret takes the whole list and the option is emptied of what it held; locked, the option does.
def store [gateways: list<string>, option: list<string>]: nothing -> nothing {
    # a gateway that is no mac would be stored and never read back
    if not ($gateways | all { $in =~ $MAC }) { error make {msg: $"no mac among the gateways: ($gateways | str join ', ')"} }
    assert (($gateways | uniq | length) == ($gateways | length)) "store: a gateway twice, taking it back would leave one"
    assert ($OPTION =~ '^[^/]+/[^/.]+\.[^.]+$') $"store: dot set takes no ($OPTION)"
    if not (secrets-unlocked) { return (dot-set ($gateways | to nuon)) }

    # emptied, never deleted (root keeps a secret it is not sent); renamed in, so a concurrent apply never packs half
    $gateways | each { $"($in)\n" } | str join | save-atomic $SECRET --mode $SECRET_MODE
    assert ((secret-listed) == $gateways) "store: the secret does not hold the list, the option keeps its copy"

    if ($option | is-not-empty) { dot-set "[]" }
}

# The rejoin's dispatchers finish a moment after nmcli returns; /run/trusted-network is their answer.
def await-trusted [dev: string, want: bool]: nothing -> any {
    assert ($dev != "") "await-trusted: no link to watch, an empty list would read as not trusted"
    assert ($AWAIT_TRIES > 0) "await-trusted: it never looks"
    for _ in 1..$AWAIT_TRIES {
        if ($dev in (trusted-links)) == $want { return }
        sleep $AWAIT_STEP
    }

    let cause = if $want { "is not trusted: its gateway answered another mac" } else { "is still trusted" }
    error make {msg: $"($dev) rejoined, but it ($cause)"}
}

def link []: nothing -> record {
    let link = uplink
    if $link == null { error make {msg: "no wired or wifi link with a gateway"} }
    if $link.dev in (file-lines $HOME_NETWORK) { error make {msg: $"($link.dev) is home, set by home_gateways"} }
    $link
}

# Trusted network: get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    assert ($HOME_NETWORK != $TRUSTED_NETWORK) $"trust: every trusted link in ($HOME_NETWORK) would read as home"
    assert ($HOME_NETWORK | str starts-with "/run/") $"trust: ($HOME_NETWORK) would name last boot's links"

    switch-run {
        label: "Trusted network"
        # home is not this switch's to take back: hidden there, not on with an off that fails
        available: {|| let link = uplink; $link != null and $link.dev not-in (file-lines $HOME_NETWORK) }
        text: {||
            let link = uplink
            if $link == null { "no network" } else if $link.dev in (file-lines $HOME_NETWORK) { "home" }
        }
        is-on: {|| let link = uplink; $link != null and $link.dev in (trusted-links) }
        on: {||
            # a rejoined wifi has a random mac: storing a listed one again reruns the home step
            let link = link
            # the option is the public repo's platform file, which the next dot sync pushes
            if not (secrets-unlocked) and (profile-has secrets) {
                error make {msg: "configs/secrets is locked: unlock it to trust this network"}
            }
            let ssid = keyed-ssid $link.dev
            # live first, so a dismissed prompt or a refused rejoin stores nothing
            root-run trust on
            await-trusted $link.dev true
            # after the rejoin: the gateway has answered it
            let mac = gateway-mac $link
            if $ssid != null and $mac =~ $MAC_RANDOM and (secrets-unlocked) {
                wifi-store (wifi-listed | append $ssid | uniq)
                return {said: $"Trusted ($ssid) by its password"}
            }
            let option = option-listed
            store (listed $option | append $mac | uniq) $option
            {said: $"Trusted ($link.dev), gateway ($mac)"}
        }
        off: {||
            let link = link
            let mac = gateway-mac $link
            let ssid = keyed-ssid $link.dev
            let ssids = wifi-listed
            let by_ssid = $ssid != null and $ssid in $ssids
            let option = option-listed
            let gateways = listed $option
            if $mac not-in $gateways and not $by_ssid {
                error make {msg: (if (secrets-unlocked) {
                    $"gateway ($mac) is not on the trusted list"
                } else {
                    "configs/secrets is locked: unlock it to change the trusted list"
                })}
            }
            let kept = $gateways | where $it != $mac
            assert (($gateways | length) - ($kept | length) <= 1) $"trust: forgetting ($mac) drops ($gateways | length) to ($kept | length)"
            root-run trust off
            await-trusted $link.dev false
            if $by_ssid { wifi-store ($ssids | where $it != $ssid) }
            if $mac in $gateways { store $kept $option }
            {said: (if $by_ssid { $"Forgot ($ssid)" } else { $"Forgot ($link.dev), gateway ($mac)" })}
        }
    } $action --json=$json
}
