use module.nu *
use ../networkmanager/scripts/lib/dispatch.nu [TOR_ROUTER]

export const meta = {packages: {native: [polkit tor]}, reads: [base/ssh]}

const PERSONA = "/etc/NetworkManager/dispatcher.d/90-anonymous-persona"

# toron and toroff switch the route tor-router sets up, so they come with tor as the router does
export def link [cfg: record] {
    if (command-exists tor) { shell-aliases tor }
}

# The addresses tor-router keeps direct out wg0 beyond its routes; a host name cannot go into an nft set
def wg-hosts [ssh: record]: nothing -> string {
    [$ssh.wake_router $ssh.wake_router_tunnel $ssh.wake_host] | where $it != null and $it =~ '^\d+(\.\d+){3}$'
    | str join " "
}

export def system [cfg: record] {
    # no tor-router without the tor it routes into
    if $env.FORM_FACTOR? == "wsl" or not (command-exists tor) { return [] }

    [
        (file-copy config/torrc /etc/tor/torrc)
        # vendored from edu4rdshl/tor-router: no package upgrade can restore its fail-open unit
        (file-render scripts/tor-router.nu $TOR_ROUTER {WG_HOSTS: (wg-hosts $cfg.deps."base/ssh")} --mode 755
            --then [sh -c $"! systemctl is-active -q tor-router.service || ($TOR_ROUTER) start"])
        # no Requires=tor.service: a tor restart must not tear the table down; the poke puts a fresh install onto tor
        (unit-file services/tor-router.service --then [sh -c $"[ ! -x ($PERSONA) ] || exec ($PERSONA) '' tor-arrived"])
    ]
}
