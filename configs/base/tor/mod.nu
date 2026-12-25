use std/assert
use module.nu *
use ../networkmanager/scripts/lib/dispatch.nu [TOR_ROUTER]

export const meta = {packages: {native: [polkit tor]}, reads: [base/ssh]}

const PERSONA = "/etc/NetworkManager/dispatcher.d/90-anonymous-persona"

# toron and toroff switch the route tor-router sets up, so they come with tor as the router does
export def link [cfg: record] {
    assert ("config/aliases.nu" | path exists) "tor: shell-aliases finds no file and declares nothing"
    if (command-exists tor) { shell-aliases tor }
}

# The addresses tor-router keeps direct out wg0 beyond its routes; a host name cannot go into an nft set
def wg-hosts [ssh: record]: nothing -> string {
    # tor-router splits the list by spaces
    let hosts = [$ssh.wake_router $ssh.wake_router_tunnel $ssh.wake_host] | compact
    assert ($hosts | all { $in !~ '\s' }) $"wg-hosts: more than one host in one option: ($hosts | to nuon)"
    $hosts | where $it =~ '^\d+(\.\d+){3}$'
    | str join " "
}

export def system [cfg: record] {
    # no tor-router without the tor it routes into
    if $env.FORM_FACTOR? == "wsl" or not (command-exists tor) { return [] }

    assert ("base/ssh" in $meta.reads) "tor: base/ssh's hosts are read without being declared"
    let router = open --raw scripts/tor-router.nu
    let torrc = file-lines config/torrc
    # redirected to a port tor does not hold, every connection of a lockdown fails
    for port in [[const directive]; [TRANS_PORT TransPort] [DNS_PORT DNSPort]] {
        let number = $router | parse --regex ('(?m)^const ' + $port.const + ' = (?<n>\d+)$') | get --optional 0.n
        assert ($"($port.directive) 127.0.0.1:($number)" in $torrc) $"tor: torrc opens no ($port.directive) ($number)"
    }
    assert ($router | str contains 'const WG_HOSTS = "@WG_HOSTS@"') "tor: tor-router has no place for the wg0 hosts"
    assert ($torrc | any { $in =~ '^VirtualAddrNetworkIPv4 127\.192\.0\.0/10\b' }) "tor: torrc maps onions outside what the ruleset sends to tor"

    [
        (file-copy config/torrc /etc/tor/torrc)
        # vendored from edu4rdshl/tor-router: no package upgrade can restore its fail-open unit
        (file-render scripts/tor-router.nu $TOR_ROUTER {WG_HOSTS: (wg-hosts $cfg.deps."base/ssh")} --mode 755
            --then [sh -c $"! systemctl is-active -q tor-router.service || ($TOR_ROUTER) start"])
        # no Requires=tor.service: a tor restart must not tear the table down; the poke puts a fresh install onto tor
        (unit-file services/tor-router.service --then [sh -c $"[ ! -x ($PERSONA) ] || exec ($PERSONA) '' tor-arrived"])
    ]
}
