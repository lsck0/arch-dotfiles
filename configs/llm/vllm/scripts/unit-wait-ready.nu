#!/usr/bin/nu --no-config-file
# Proxy ExecStartPre: starts unit, waits for url, else stops it, exit 1; timeout stays below TimeoutStartSec.
# An inactive unit, as after a start its ExecCondition skipped, ends the wait at once: exit 1, nothing to stop.
use std/assert

const POLL_INTERVAL = 2sec
const REQUEST_TIMEOUT = 5sec

def give-up [scope: list<string>, unit: string]: nothing -> nothing {
    assert ($unit | str ends-with ".service") $"unit-wait-ready: ($unit) is no service to stop"
    print --stderr $"unit-wait-ready: ($unit) did not become ready, giving up"
    ^systemctl ...$scope stop $unit
    exit 1
}

def main [unit: string, url: string, timeout: duration, port: int, --user]: nothing -> nothing {
    assert ($url | str starts-with "http://127.0.0.1:") $"unit-wait-ready: ($url) is not a local backend"
    assert ($timeout > $POLL_INTERVAL) $"unit-wait-ready: ($timeout) ends before the second look"
    assert ($url !~ $"^http://127\\.0\\.0\\.1:($port)/") $"unit-wait-ready: ($url) is the proxy's own port, it would wait for itself"
    let scope = if $user { [--user] } else { [] }
    # who woke the backend: the clients on the socket's port besides the proxy
    let sockets = do { ^ss -Htnp $"\( sport = :($port) or dport = :($port) \)" } | complete | get stdout | lines

    $sockets | where $it !~ systemd-socket-proxyd | each { print --stderr $"unit-wait-ready: ($in)" } | ignore
    try { ^systemctl ...$scope start $unit } catch { give-up $scope $unit }
    let deadline = (date now) + $timeout

    while (date now) < $deadline {
        if (try { http get --max-time $REQUEST_TIMEOUT $url | ignore; true } catch { false }) { return }
        # inactive: its ExecCondition skipped the start or a restart, or someone stopped it
        let state = do { ^systemctl ...$scope is-active $unit } | complete | get stdout | str trim

        if $state == inactive {
            print --stderr $"unit-wait-ready: ($unit) is inactive, not waiting; its journal says why"
            exit 1
        }

        if $state == failed { give-up $scope $unit }
        sleep $POLL_INTERVAL
    }

    give-up $scope $unit
}
