#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [switch-run]
use ../../configs/base/tor/scripts/anonymous-socks.nu *

const STATES = [on off]
const LIST_HEADER = "[ProxyList]"
const PROXY_LINE = '^socks5 127\.0\.0\.1 \d+$'

# Anonymous SOCKS: get [--json], on, off, toggle (bare call); check, newnym, proxylist, proxyconf, proxyconf-path, slice work on the pool.
def main [action: string = "toggle", --json] {
    switch-run {
        label: "Anonymous SOCKS"
        available: {|| which tor | is-not-empty }
        is-on: {||
            let status = anonymous-socks-status
            assert ($status in $STATES) $"anonymous-socks: the pool is ($status), neither on nor off"
            $status == on
        }
        on: {|| anonymous-socks-up }
        off: {|| anonymous-socks-down }
    } $action --json=$json
}

# every pool port reachable and leaving through a tor exit
def "main check" [] { anonymous-socks-check }

# fresh circuits for new streams
def "main newnym" [] { anonymous-socks-newnym }

# the [ProxyList] block of the live pool
def "main proxylist" [] {
    let block = anonymous-socks-proxylist
    let proxies = $block | lines | skip 1
    assert (($block | lines | first) == $LIST_HEADER) $"proxylist: it starts with ($block | lines | first), proxychains reads no proxy"
    assert ($proxies | all { $in =~ $PROXY_LINE }) $"proxylist: a hop that is not the local pool: ($proxies | str join ', ')"
    assert (($proxies | uniq | length) == ($proxies | length)) "proxylist: a port twice takes twice the traffic"
    assert ($block | str ends-with "\n") "proxylist: the last proxy runs into what follows it"
    $block | print -n
}

# the whole proxychains config of the live pool
def "main proxyconf" [] {
    let config = anonymous-socks-proxyconf
    let lines = $config | lines
    assert ("proxy_dns" in $lines) "proxyconf: names would resolve outside tor"
    assert ("round_robin" in $lines) "proxyconf: every connection would leave through the first port"
    assert ("chain_len = 1" in $lines) "proxyconf: a longer chain would go through tor twice"
    assert (($lines | where $it == $LIST_HEADER | length) == 1) $"proxyconf: not one ($LIST_HEADER)"
    assert ($config | str ends-with (anonymous-socks-proxylist)) "proxyconf: a setting after the list reads as a proxy"
    $config | print -n
}

# where up writes that config, which anonymous-socks-proxychains reads
def "main proxyconf-path" [] {
    let path = anonymous-socks-proxyconf-path
    assert ($path != "") "proxyconf-path: proxychains would fall back to its system config"
    assert ($path !~ "\n") $"proxyconf-path: the wrapper reads one line, not ($path)"
    print $path
}

# the slice anonymous-socks-proxychains puts its scope in
def "main slice" [] {
    assert ($SLICE | str ends-with ".slice") $"slice: systemd-run takes ($SLICE) for no slice"
    assert ("-" not-in $SLICE) $"slice: the dash nests ($SLICE) in another one, past the guard on its cgroup"
    print $SLICE
}
