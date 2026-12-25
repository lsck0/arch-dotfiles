#!/usr/bin/env -S nu --no-config-file
# only the managers write these ids and journald sets _PID, so a local logger --journald cannot fake a kill

use std/assert

const OOMD_KILL_ID = "d989611b15e44c9dbf31e3c81256e4ed"
const KERNEL_KILL_ID = "fe6faa94e7774663a0da52717891d8ef"

def main []: nothing -> nothing {
    # an id journalctl cannot match leaves the follower silent for good
    assert ([$OOMD_KILL_ID $KERNEL_KILL_ID] | all { $in =~ '^[0-9a-f]{32}$' }) "oom-notify: a message id that is no 128-bit hex"
    assert ($OOMD_KILL_ID != $KERNEL_KILL_ID) "oom-notify: both killers under one id"
    let manager = $env.MANAGERPID? | default ""

    if $manager == "" {
        print --stderr "oom-notify runs as a user unit"
        exit 1
    }

    let manager_unit = $"user@(^id -u | str trim).service"
    let matches = [$"MESSAGE_ID=($OOMD_KILL_ID)" $"MESSAGE_ID=($KERNEL_KILL_ID)" _PID=1 $"_PID=($manager)"]

    for line in (^journalctl --no-pager -f -n 0 -o json ...$matches | lines) {
        let entry = $line | from json
        let unit = $entry.USER_UNIT? | default $entry.UNIT? | default "unknown unit"

        # a kill repeats on user@UID.service and every ancestor slice; only the leaf service or scope names it
        if $unit == $manager_unit or ($unit | str ends-with ".slice") { continue }
        # an ad-hoc systemd-run scope (fence) set its own MemoryMax: the kill is its cap working, and its caller sees it
        if $unit =~ '^run-(u[0-9]+|p[0-9]+-i[0-9]+)\.' { continue }

        let source = if $entry.MESSAGE_ID? == $OOMD_KILL_ID { "systemd-oomd, memory pressure" } else {
            "kernel OOM killer, last resort"
        }
        let message = $entry.MESSAGE? | if ($in | describe) == string { $in } else { "OOM kill event" }

        # normal, not critical: nothing waits on an answer, so the card times out and the history keeps it
        let sent = ^notify-send -u normal -a oomd -- $"Killed: ($unit)" $"($message) \(($source)\)" | complete
        if $sent.exit_code != 0 { print --stderr $"Killed: ($unit): not shown: ($sent.stderr | str trim)" }
    }
}
