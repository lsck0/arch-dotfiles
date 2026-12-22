# Wake through the router's wol-pc and wait for sshd behind the knock; ipv4 only: the knock sets hold ipv4 only.
use ../../../../scripts/lib/state.nu [file-lines]
use ../../../../scripts/lib/usage.nu [die]
use ../../../../scripts/lib/network.nu [HOME_NETWORK WG_IFACE]

const PROBE_TIMEOUT_S = 2
const ROUTER_TIMEOUT_S = 5
const WAKE_TRIES = 45
const WAKE_INTERVAL = 2sec

# Why the host is out of reach from here, or null when home or the tunnel routes its lan address.
export def reach-blocker [at_home: bool, wg_up: bool, route_dev: string]: nothing -> any {
    if $at_home { return null }
    if not $wg_up { return $"away from home and ($WG_IFACE) is down; bring the home vpn up first \(bar: network, Home VPN\)" }

    if $route_dev != $WG_IFACE {
        $"the host's address routes out ($route_dev), not ($WG_IFACE): this network shadows the home lan"
    }
}

# The router address that sends the wake packet: lan at home, tunnel away (a foreign fritzbox shares the subnet).
export def router-address [config: record, at_home: bool, route_dev: string]: nothing -> any {
    if $config.router == null { return null }
    if $at_home { return $config.router }
    if $config.router_tunnel != null { return $config.router_tunnel }

    if $route_dev == $WG_IFACE { $config.router }
}

def at-home []: nothing -> bool { file-lines $HOME_NETWORK | is-not-empty }

def wg-up []: nothing -> bool { $"/sys/class/net/($WG_IFACE)" | path exists }

# The interface the kernel would send to address through.
def route-dev [address: string]: nothing -> string {
    do { ^ip -o route get $address } | complete | get stdout | parse --regex 'dev (?<dev>\S+)' | get --optional 0.dev
    | default ""
}

# Where this machine sits (home, the tunnel, away) and why host is out of reach from here, null when it is not.
export def host-reach [host: string]: nothing -> record<network: string, blocker: any> {
    let home = at-home
    let wg = wg-up

    {
        network: (if $home { "home" } else if $wg { $WG_IFACE } else { "away" })
        blocker: (reach-blocker $home $wg (route-dev $host))
    }
}

def port-open [host: string, port: int]: nothing -> bool {
    (do { ^nc -4 -z -w $PROBE_TIMEOUT_S $host ($port | into string) } | complete).exit_code == 0
}

# The knock sequence (base/nftables) that lets this address through to the hidden sshd port.
export def knock [config: record]: nothing -> nothing { ^knock -4 $config.host ...($config.knock | each { into string }) }

# Knocks, then probes the hidden sshd port; the knock only opens it once the host's firewall is up. sshd logs each
# probe as a preauth close, so a caller that connects anyway knocks and lets ssh retry instead.
export def knock-open [config: record, tries: int]: nothing -> bool {
    for _ in 1..$tries {
        knock $config
        if (port-open $config.host $config.port) { return true }
    }

    false
}

# Wakes config.host through the router and waits until the knock opens its sshd; dies when it cannot.
export def host-wake [
    config: record
    --unlock-interactive # at the initramfs LUKS prompt (unlock_port) ask once and wait, else die naming the command
]: nothing -> nothing {
    let home = at-home
    let wg = wg-up

    if not $home and not $wg { die (reach-blocker $home $wg "") }

    if $config.router == null { die $"($config.host) does not answer and no router is set to wake it \(base/ssh.wake_router\)" }
    let router_dev = route-dev $config.router
    let router = router-address $config $home $router_dev

    if $router == null {
        die $"($config.router) routes out ($router_dev), not ($WG_IFACE), and no tunnel address is set \(base/ssh.wake_router_tunnel\)"
    }

    # the tunnel address checks against the router's lan host key, in the homelab's known_hosts (base/ssh hosts block)
    let key = [-o $"HostKeyAlias=($config.router)" -o $"UserKnownHostsFile=($nu.home-dir)/.ssh/known_hosts.homelab"]
    let sent = do { ^ssh -o $"ConnectTimeout=($ROUTER_TIMEOUT_S)" ...$key $"root@($router)" wol-pc } | complete
    if $sent.exit_code != 0 { die $"the router at ($router) did not send the magic packet: ($sent.stderr | str trim)" }

    # the packet still wakes a host this network shadows: only the ssh after it has to go through the router
    let blocker = reach-blocker $home $wg (route-dev $config.host)
    if $blocker != null { die $"magic packet sent, but ($blocker); ssh in from the router" }

    print --stderr $"magic packet sent, waiting for ($config.host) ..."
    mut unlocked = false

    for _ in 1..$WAKE_TRIES {
        if (knock-open $config 1) { return }

        let unlock = $config.unlock_port?
        if not $unlocked and $unlock != null and (port-open $config.host $unlock) {
            if not $unlock_interactive {
                die $"($config.host) waits for its disk passphrase: ssh -4 -p ($unlock) root@($config.host), then run this again"
            }

            # tinysshd stays up until the boot leaves the initramfs: ask once, then wait for the real sshd
            try { ^ssh -4 -p $unlock $"root@($config.host)" }
            $unlocked = true
        }

        sleep $WAKE_INTERVAL
    }

    die $"($config.host) did not answer ssh or the unlock prompt within ~($WAKE_TRIES * $WAKE_INTERVAL)"
}
