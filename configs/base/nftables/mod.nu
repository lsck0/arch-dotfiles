use std/assert
use module.nu *
use ../networkmanager/scripts/lib/dispatch.nu [EDUVPN_IFACE VPN_IFACE]

# reads, not deps: the firewall never waits on another module's packages, a fresh install gets it from the first run
export const meta = {packages: {native: [nftables]}, volatile: true, reads: [base/networkmanager base/ssh]}

export const options = {
    ssh_knock_window: {
        type: string
        default: "1h"
        doc: "How long a successful SSH port-knock keeps that IP allowed through to base/ssh.port, nft timeout syntax"
        label: "SSH knock access window"
    }
    ssh_rate: {
        type: string
        default: "30/minute burst 30 packets"
        doc: "New connections to base/ssh.port one address may open before the rest are dropped, nft limit syntax"
        label: "SSH connection rate"
    }
    pentest_listeners: {
        type: bool
        default: false
        doc: ("Let tun0 (a lab vpn) reach the pentest listener ports (handlers, payload servers) while a trusted "
            + "link has the inbound ruleset loaded; for machines with the pentesting group")
        label: "Pentest listeners on tun0"
    }
}

const DIR = "/etc/nftables.d"
const HOOK = "/etc/pacman.d/hooks/fw-egress-uids.hook"
# fw-egress' and fw-inbound's load, from scripts/fw-load.sh
const LOAD = "/usr/local/bin/fw-load"
const UNITS = [fw-inbound.service fw-lockdown.service fw-egress.service fw-devtools.service]
# where devtools-guard puts each module's port into fw-devtools' set, read by fw-devtools.nft's include
export const DEVTOOLS_DIR = $"($DIR)/devtools.d"
const NFT_DURATION = '^(\d+(ms|[dhms]))+$'
const NFT_RATE = '^\d+/(second|minute|hour|day)( burst \d+ packets)?$'
const PENTEST_LINKS = 'elements = { "tun0" }'
const KNOCK_LENGTH = 3
const PORT_MAX = 65535
# commented out without sshd, so a knock opens no unprivileged port another process could listen on
const SSH_RULES_ON = ""
const SSH_RULES_OFF = "# "
const LOCKDOWN_START = "systemctl try-reload-or-restart fw-lockdown.service
systemctl is-active -q fw-inbound.service fw-lockdown.service || systemctl start fw-lockdown.service"

# One --then reloading each running unit in turn, as a loader they share changed; one failing still reloads the rest,
# and fails the --then.
def units-reload [...units: string]: nothing -> list<string> {
    let unknown = $units | where $it not-in $UNITS
    assert ($unknown | is-empty) $"units-reload: not firewall units: ($unknown | str join ' ')"
    assert ($units | is-not-empty) "units-reload: no unit, a changed loader would never run"
    let reloads = $units | each { $"\((unit-restart $in --reload --if-running | last)\) || status=1" }
    [sh -c (["status=0" ...$reloads "exit $status"] | str join "; ")]
}

export def system [cfg: record] {
    # nft also arrives under wsl as docker's dependency, where windows owns the firewall
    if not (command-exists nft) or $env.FORM_FACTOR? == "wsl" { return [] }

    if not ($cfg.ssh_knock_window =~ $NFT_DURATION) {
        error make {msg: $"nftables: ssh_knock_window ($cfg.ssh_knock_window) is not an nft duration"}
    }

    if not ($cfg.ssh_rate =~ $NFT_RATE) {
        error make {msg: $"nftables: ssh_rate ($cfg.ssh_rate) is not an nft limit rate"}
    }

    let ssh = $cfg.deps."base/ssh"
    let knock = $ssh.knock
    let distinct = ($knock | uniq | length) == $KNOCK_LENGTH and ($knock | length) == $KNOCK_LENGTH

    if not $distinct or $ssh.port in $knock or ($knock | any { $in < 1 or $in > $PORT_MAX }) {
        error make {
            msg: $"nftables: base/ssh knock ($knock | to nuon) is not ($KNOCK_LENGTH) distinct ports other than sshd's"
        }
    }

    # without networkmanager no link is ever trusted: fail closed
    let policy = $cfg.deps?."base/networkmanager"?.untrusted_policy? | default lockdown-tor

    let inbound = {
        SSH_KNOCK_WINDOW: $cfg.ssh_knock_window, SSH_PORT: $ssh.port
        KNOCK_1: $knock.0, KNOCK_2: $knock.1, KNOCK_3: $knock.2, SSH_RATE: $cfg.ssh_rate
        PENTEST_LINKS: (if $cfg.pentest_listeners { $PENTEST_LINKS } else { "" })
        SSH_RULE_PREFIX: (if $ssh.server { $SSH_RULES_ON } else { $SSH_RULES_OFF })
    }

    let inbound_text = open --raw config/fw-inbound.nft
    assert ($inbound | columns | all {|key| $inbound_text | str contains $"@($key)@" }) "nftables: fw-inbound.nft leaves an option out"
    # any other word disables fw-egress below
    assert ($policy in [lockdown-tor firewall-only off]) $"nftables: no policy ($policy)"

    # reload only on a changed ruleset (it empties knock and portal sets); a fw-egress start would cut this run
    [
        (file-copy scripts/fw-devtools-load.sh /usr/local/bin/fw-devtools-load --mode 755
            --then (unit-restart fw-devtools.service --reload --if-running))
        (file-copy scripts/fw-load.sh $LOAD --mode 755
            --then (units-reload fw-egress.service fw-inbound.service))
        # units first, so a fresh install's ruleset reload finds them
        ($UNITS | each {|u| unit-file $"services/($u)" --then (unit-restart $u --reload --if-running) })
        (file-render config/fw-inbound.nft $"($DIR)/fw-inbound.nft" $inbound
            --then (unit-restart fw-inbound.service --reload --if-running))
        # the inbound lockdown holds from the first run, unless a trusted link already loaded fw-inbound
        (file-copy config/fw-lockdown.nft $"($DIR)/fw-lockdown.nft" --then [sh -c $LOCKDOWN_START])
        # the escape uids are filled in by the unit at start, so it never waits on tor being installed
        (file-render config/fw-egress.nft $"($DIR)/fw-egress.nft" {VPN_IFACE: $VPN_IFACE EDUVPN_IFACE: $EDUVPN_IFACE}
            --then (unit-restart fw-egress.service --reload --if-running))
        (file-copy config/fw-egress-uids.hook $HOOK)
        # the owner uids are filled in by the unit at start, from the owners record the system layer keeps
        (file-copy config/fw-devtools.nft $"($DIR)/fw-devtools.nft"
            --then (unit-restart fw-devtools.service --reload --if-running))
        (unit-enable fw-devtools.service --now)
        (unit-disable fw-inbound.service)
        (unit-enable fw-lockdown.service)
        # fail closed: without tor, pacman's escape in fw-egress.nft is how tor gets installed
        (if $env.FORM_FACTOR? != "vm" and $policy == lockdown-tor {
            unit-enable fw-egress.service
        } else {
            unit-disable fw-egress.service --now
        })
    ]
}

# The file devtools-guard writes for name: a user layer opens its port only once this exists, as the system layer may
# run after it (a fresh install, DOT_SYSTEM=skip); a module lists it in meta.inputs (from DEVTOOLS_DIR, a const) so its
# appearing re-plans that.
def devtools-guard-file [name: string]: nothing -> path {
    assert ($name =~ '^[\w-]+$') $"devtools-guard-file: ($name) leaves ($DEVTOOLS_DIR)"
    $"($DEVTOOLS_DIR)/($name).nft"
}

# A CDP client's launch args: its remote debugging port once name's guard file exists, else none, as unguarded every
# local uid could drive the client.
export def devtools-port-args [name: string, port: int]: nothing -> list<string> {
    assert ($port in 1..$PORT_MAX) $"devtools-port-args: ($name) on port ($port)"
    if (devtools-guard-file $name | path exists) { [$"--remote-debugging-port=($port)"] } else { [] }
}

# Declares a module's unauthenticated loopback port (or ports), so fw-devtools lets only the desktop owners connect;
# --backend: the port a proxy on port forwards to, open to the owners and that proxy's --backend-user alone;
# without --backend-user the proxy is an owner's user service, which the owners' rule already lets through.
export def devtools-guard [name: string, port: oneof<int, list<int>>, --backend: int, --backend-user: string]: nothing -> any {
    if not (command-exists nft) or $env.FORM_FACTOR? == "wsl" { return null }
    let guarded = [$port $backend] | flatten | compact
    assert ($guarded | is-not-empty) $"devtools-guard ($name): no port"
    assert ($guarded | all { $in in 1..$PORT_MAX }) $"devtools-guard ($name): no port number in ($guarded | to nuon)"
    let ports = $guarded | str join ", "
    let proxy = if $backend == null or $backend_user == null { "" } else {
        if $backend_user !~ '^[a-z_][a-z0-9_-]*$' {
            error make {msg: $"devtools-guard ($name): --backend-user ($backend_user) is not a user name"}
        }
        $"insert rule inet fw_devtools output oifname \"lo\" tcp dport ($backend) meta skuid ($backend_user) accept\n"
    }
    (file-text (devtools-guard-file $name) $"add element inet fw_devtools ports { ($ports) }\n($proxy)"
        --then (unit-restart fw-devtools.service --reload --if-running))
}
