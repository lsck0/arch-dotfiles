#!/usr/bin/env -S nu --no-config-file
# Trusts the default route's gateway mac (no lockdown, no homelab wiring); a secret: a mac is all a rogue AP needs.

use lib.nu [DOT switch-run trusted-links option-value failure-raise]
use ../lib/secrets.nu [secret-is-plaintext OWNER_WITNESS]
use ../lib/profile.nu [profile-has]
use ../lib/state.nu [EXIT_PENDING file-lines save-atomic]

const SECRET = path self ../../configs/secrets/keys/trusted-gateways
const WITNESS = path self ../.. | path join $OWNER_WITNESS
const MODULE = "base/networkmanager"
const KEY = "trusted_gateways"
const OPTION = $"($MODULE).($KEY)"
# the links 70-home-network decided home; trusted too, but by home_gateways, which this switch does not change
const HOME_NETWORK = "/run/home-network"

# The physical link of the default route and its gateway's mac, null without one.
def uplink []: nothing -> any {
    let route = ^ip -j -4 route show default | from json
        | where {|r| $r.gateway? != null and ($"/sys/class/net/($r.dev)/device" | path exists) }
        | sort-by {|r| $r.metric? | default 0 } | get --optional 0
    if $route == null { return null }
    let mac = ^ip -j neigh show $route.gateway dev $route.dev | from json | get --optional 0.lladdr
    if $mac == null { return null }
    {dev: $route.dev, mac: ($mac | str lowercase)}
}

# Home is not this switch's to take back: hidden there (available false), not on with an off that fails.
def uplink-switchable []: nothing -> bool { let link = uplink; $link != null and $link.dev not-in (file-lines $HOME_NETWORK) }

def option-listed []: nothing -> list<string> { option-value $MODULE $KEY | str lowercase }

# Locked, the file is git-crypt's blob: nothing readable.
def secret-listed []: nothing -> list<string> {
    if not (secret-is-plaintext $SECRET) { return [] }
    open --raw $SECRET | lines | where $it =~ '^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$' | str lowercase
}

# option: option-listed, read once per flip (each read is a whole dot set)
def listed [option: list<string>]: nothing -> list<string> { (secret-listed) ++ $option | uniq }

# A pending system part is no failure: the network follows on the next system apply, as the toast ({said}) says.
def settled [run: record]: nothing -> any {
    if $run.exit_code == $EXIT_PENDING {
        {said: "Saved; the network changes with the next dot apply --system"}
    } else {
        $run | failure-raise dot
    }
}

# Unlocked, the secret takes the whole list and the option is emptied of what it held; locked, the option does.
def store [gateways: list<string>, option: list<string>]: nothing -> any {
    if not (secret-is-plaintext $WITNESS) {
        return (settled (^nu --no-config-file $DOT set --machine $OPTION ($gateways | to nuon) | complete))
    }
    # emptied, never deleted (root keeps a secret it is not sent); renamed in, so a concurrent apply never packs half
    $gateways | each { $"($in)\n" } | str join | save-atomic $SECRET --mode 600
    if ($option | is-not-empty) {
        settled (^nu --no-config-file $DOT set --machine $OPTION "[]" | complete)
    } else {
        settled (^nu --no-config-file $DOT apply --system | complete)
    }
}

def link []: nothing -> record {
    let link = uplink
    if $link == null { error make {msg: "no wired or wifi link with a gateway"} }
    if $link.dev in (file-lines $HOME_NETWORK) { error make {msg: $"($link.dev) is home, set by home_gateways"} }
    $link
}

# Trusted network: get [--json] prints the state, on, off or toggle switches it, a bare call toggles.
def main [action: string = "toggle", --json] {
    switch-run {
        label: "Trusted network"
        available: {|| uplink-switchable }
        is-on: {|| let link = uplink; $link != null and $link.dev in (trusted-links) }
        on: {||
            # a rejoined wifi has a random mac: storing a listed one again reruns the home step
            let link = link
            # the option is the public repo's platform file, which the next dot sync pushes
            if not (secret-is-plaintext $WITNESS) and (profile-has secrets) {
                error make {msg: "configs/secrets is locked: unlock it to trust this network"}
            }
            let option = option-listed
            store (listed $option | append $link.mac | uniq) $option | default {said: $"Trusted ($link.dev), gateway ($link.mac)"}
        }
        off: {||
            let option = option-listed
            let gateways = listed $option
            let mac = (link).mac
            if $mac not-in $gateways {
                error make {msg: (if (secret-is-plaintext $WITNESS) {
                    $"gateway ($mac) is not on the trusted list"
                } else {
                    "configs/secrets is locked: unlock it to change the trusted list"
                })}
            }
            store ($gateways | where $it != $mac) $option
        }
    } $action --json=$json
}
