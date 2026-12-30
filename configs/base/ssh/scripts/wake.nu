# Wake through the router's wol-pc and wait for sshd behind the knock; ipv4 only: the knock sets hold ipv4 only.
use std/assert
use ../../../../scripts/lib/state.nu [file-lines]
use ../../../../scripts/lib/usage.nu [die]
use ../../../../scripts/lib/network.nu [HOME_NETWORK WG_IFACE]

const PROBE_TIMEOUT_S = 2
const ROUTER_TIMEOUT_S = 5
const PORT_MAX = 65535
const WAKE_TRIES = 45
const WAKE_INTERVAL = 2sec
# how often the passphrase is asked for, and the tries a boot gets to leave the initramfs before the next one
const UNLOCK_SESSIONS = 5
const UNLOCK_GRACE_TRIES = 5

# Why the host is out of reach from here, or null when home or the tunnel routes its lan address.
export def reach-blocker [at_home: bool, wg_up: bool, route_dev: string]: nothing -> any {
    assert ($WG_IFACE != "") "reach-blocker: an unroutable host would count as the tunnel's"
    assert ($route_dev !~ '\s') $"reach-blocker: ($route_dev | to nuon) is no interface"
    if $at_home { return null }
    if not $wg_up { return $"away from home and ($WG_IFACE) is down; bring the home vpn up first \(bar: network, Home VPN\)" }

    if $route_dev != $WG_IFACE {
        $"the host's address routes out ($route_dev), not ($WG_IFACE): this network shadows the home lan"
    }
}

# The router address that sends the wake packet: lan at home, tunnel away (a foreign fritzbox shares the subnet).
export def router-address [config: record, at_home: bool, route_dev: string]: nothing -> any {
    # ssh takes root@ for a host of that name
    assert ($config.router != "") "router-address: the router is an empty string, not null"
    assert ($config.router_tunnel != "") "router-address: the tunnel address is an empty string, not null"
    if $config.router == null { return null }
    if $at_home { return $config.router }
    if $config.router_tunnel != null { return $config.router_tunnel }

    if $route_dev == $WG_IFACE { $config.router }
}

def at-home []: nothing -> bool { file-lines $HOME_NETWORK | is-not-empty }

def wg-up []: nothing -> bool {
    assert ($WG_IFACE =~ '^[\w.-]+$') $"wg-up: ($WG_IFACE | to nuon) is no interface, the dir itself always exists"
    $"/sys/class/net/($WG_IFACE)" | path exists
}

# The interface the kernel would send to address through.
def route-dev [address: string]: nothing -> string {
    assert ($address != "") "route-dev: no address to route"
    do { ^ip -o route get $address } | complete | get stdout | parse --regex 'dev (?<dev>\S+)' | get --optional 0.dev
    | default ""
}

# Where this machine sits (home, the tunnel, away) and why host is out of reach from here, null when it is not.
export def host-reach [host: string]: nothing -> record<network: string, blocker: any> {
    let home = at-home
    let wg = wg-up
    let blocker = reach-blocker $home $wg (route-dev $host)
    assert (not $home or $blocker == null) $"host-reach: at home, yet ($blocker)"
    assert ($home or $wg or $blocker != null) $"host-reach: ($host) counts as in reach with neither home nor tunnel"

    {network: (if $home { "home" } else if $wg { $WG_IFACE } else { "away" }), blocker: $blocker}
}

def port-open [host: string, port: int]: nothing -> bool {
    assert ($port in 1..$PORT_MAX) $"port-open: ($port) is no port, ($host) would read as closed"
    (do { ^nc -4 -z -w $PROBE_TIMEOUT_S $host ($port | into string) } | complete).exit_code == 0
}

# The knock sequence (base/nftables) that lets this address through to the hidden sshd port.
export def knock [config: record]: nothing -> nothing {
    assert ($config.knock | is-not-empty) $"knock: no sequence for ($config.host)"
    assert ($config.knock | all { $in in 1..$PORT_MAX }) $"knock: no ports: ($config.knock | to nuon)"
    ^knock -4 $config.host ...($config.knock | each { into string })
}

# Knocks, then probes the hidden sshd port; the knock only opens it once the host's firewall is up. sshd logs each
# probe as a preauth close, so a caller that connects anyway knocks and lets ssh retry instead.
export def knock-open [config: record, tries: int]: nothing -> bool {
    assert ($tries >= 1) $"knock-open: ($tries) tries, the host would never be knocked on"
    for _ in 1..$tries {
        knock $config
        if (port-open $config.host $config.port) { return true }
    }

    false
}

# Wakes config.host through the router and waits until the knock opens its sshd; dies when it cannot.
export def host-wake [
    config: record
    --unlock-interactive # at the initramfs LUKS prompt (unlock_port) ask until it unlocks, else die naming the command
]: nothing -> nothing {
    assert ($config.router != $config.host) $"host-wake: ($config.host) cannot wake itself"
    assert ($config.unlock_port? != $config.port) $"host-wake: the disk prompt would pass for sshd on ($config.port)"
    assert ($config.host != "") "host-wake: no host to wake"
    let home = at-home
    let wg = wg-up

    if not $home and not $wg { die (reach-blocker $home $wg "") }

    if $config.router == null { die $"($config.host) does not answer and no router is set to wake it \(base/ssh.wake_router\)" }
    let router_dev = route-dev $config.router
    let router = router-address $config $home $router_dev

    if $router == null {
        die $"($config.router) routes out ($router_dev), not ($WG_IFACE), and no tunnel address is set \(base/ssh.wake_router_tunnel\)"
    }

    assert ($router != $config.host) $"host-wake: ($router) is the sleeping host, not the router"
    # the tunnel address checks against the router's lan host key, in the homelab's known_hosts (base/ssh hosts block)
    let key = [-o $"HostKeyAlias=($config.router)" -o $"UserKnownHostsFile=($nu.home-dir)/.ssh/known_hosts.homelab"]
    let sent = do { ^ssh -o $"ConnectTimeout=($ROUTER_TIMEOUT_S)" ...$key $"root@($router)" wol-pc } | complete
    if $sent.exit_code != 0 { die $"the router at ($router) did not send the magic packet: ($sent.stderr | str trim)" }

    # the packet still wakes a host this network shadows: only the ssh after it has to go through the router
    let blocker = reach-blocker $home $wg (route-dev $config.host)
    if $blocker != null { die $"magic packet sent, but ($blocker); ssh in from the router" }

    print --stderr $"magic packet sent, waiting for ($config.host) ..."
    host-await $config --unlock-interactive=$unlock_interactive
}

# The step a wake stopped at, from the unlock sessions held, the last one's ssh exit code and whether its port is open.
export def wake-failure [config: record, sessions: int, last_exit: int, unlock_open: bool]: nothing -> string {
    assert ($sessions >= 0) $"wake-failure: ($sessions) unlock sessions"
    assert (not $unlock_open or $config.unlock_port? != null) "wake-failure: a prompt answers on no port"
    let waited = $WAKE_TRIES * $WAKE_INTERVAL

    if $unlock_open {
        return ($"the disk of ($config.host) is still locked: the prompt on port ($config.unlock_port) answers, but "
            + $"($sessions) sessions ended without unlocking it \(last ssh exit ($last_exit)\)")
    }

    if $sessions > 0 {
        return ($"the unlock prompt of ($config.host) is gone, so its disk is unlocked, but sshd on port ($config.port) "
            + $"did not open to the knock within ~($waited)")
    }

    let prompt = if $config.unlock_port? != null { $" nor the unlock prompt on port ($config.unlock_port)" } else { "" }
    $"($config.host) did not come up: neither sshd on port ($config.port)($prompt) answered within ~($waited) of the magic packet"
}

# Waits until the knock opens config.host's sshd, asking for the disk passphrase on the way; dies naming the failed step.
export def host-await [config: record, --unlock-interactive, --interval: duration = $WAKE_INTERVAL]: nothing -> nothing {
    assert ($interval > 0sec) $"host-await: a knock every ($interval)"
    assert ($UNLOCK_GRACE_TRIES < $WAKE_TRIES) "host-await: the wait ends before a second unlock session"
    let unlock = $config.unlock_port?
    mut unlock_open = false
    mut sessions = 0
    mut last_exit = 0
    mut tries = $WAKE_TRIES
    mut grace = 0

    while $tries > 0 {
        if (knock-open $config 1) { return }
        $unlock_open = $unlock != null and (port-open $config.host $unlock)

        if $unlock_open and not $unlock_interactive {
            die $"($config.host) waits for its disk passphrase: ssh -4 -p ($unlock) root@($config.host), then run this again"
        }

        # a closed session proves nothing: one opened before the disk asks ends by itself. tinysshd stays up for a few
        # seconds after an unlock too, so only a port open past the grace is a disk still locked
        if $unlock_open and $grace <= 0 {
            if $sessions == $UNLOCK_SESSIONS { break }
            if $sessions > 0 { print --stderr "the unlock prompt still answers, asking again (a menu there means unlocked: q)" }
            # the passphrase goes only to the pinned initramfs key (base/ssh's known_hosts.initramfs)
            $last_exit = try {
                ^ssh -4 -o StrictHostKeyChecking=yes -p $unlock $"root@($config.host)"
                0
            } catch {|e| $e.exit_code? | default 1 }
            $sessions += 1
            $grace = $UNLOCK_GRACE_TRIES
            # the time spent typing is not the boot's
            $tries = $WAKE_TRIES
        }

        $grace -= 1
        $tries -= 1
        sleep $interval
    }

    die (wake-failure $config $sessions $last_exit $unlock_open)
}
