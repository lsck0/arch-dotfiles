#!/usr/bin/nu --no-config-file
# pkexec target polkit runs unprompted: checked values only, command from the root copy's vm.nu, never the caller's

use /var/lib/dotfiles/repo/scripts/lib/vm.nu [vm-network-command]

use std/assert

const GROUP = "vmnet"
# the paths land unquoted in pasta's sh -c, so no shell metacharacters
const PATH_SAFE = '^/[A-Za-z0-9_./-]+$'
const ADDRESS = '^[0-9A-Fa-f.:]+$'
const CIDR = '^[0-9A-Fa-f.:]+/[0-9]{1,3}$'
const PORT_UNPRIVILEGED_MIN = 1024
const PORT_MAX = 65535

def checked [value: string, pattern: string, what: string]: nothing -> string {
    if $value !~ $pattern { error make {msg: $"vm-net: bad ($what): ($value)"} }
    $value
}

def main [
    socket: string, pidfile: string, log: string, host_port: int, dns: string, forward: bool, ipv6: bool,
    ...block: string
]: nothing -> nothing {
    let uid = $env.PKEXEC_UID? | default ""
    if $uid !~ '^[0-9]+$' { error make {msg: "vm-net: run it through pkexec"} }

    if $host_port < $PORT_UNPRIVILEGED_MIN or $host_port > $PORT_MAX {
        error make {msg: $"vm-net: bad port: ($host_port)"}
    }

    let net = {
        socket: (checked $socket $PATH_SAFE socket)
        pidfile: (checked $pidfile $PATH_SAFE pidfile)
        log: (checked $log $PATH_SAFE log)
        host_port: $host_port
        dns: (checked $dns $ADDRESS dns)
        forward: $forward
        ipv6: $ipv6
        block: ($block | each { checked $in $CIDR cidr })
    }

    let argv = vm-network-command $net
    assert ("pasta" in $argv) $"vm-net: polkit let a command through that starts no pasta: ($argv | str join ' ')"

    # the log is opened after the drop, so it is the caller's file
    ^setsid -f setpriv $"--reuid=($uid)" $"--regid=($GROUP)" --init-groups -- sh -c 'exec "$@" > "$0" 2>&1' $net.log ...$argv
}
