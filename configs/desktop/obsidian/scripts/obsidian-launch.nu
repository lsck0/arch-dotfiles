#!/usr/bin/env -S nu --no-config-file
# a cli call with no app running starts one in the foreground, so the cli waits in a job for the app started here

const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join scripts lib state.nu) [xdg]
use ($REPO | path join scripts lib proc.nu) [notify]

use std/assert

const SELF = path self | path expand
const OBSIDIAN = "/usr/bin/obsidian"
const WAIT_TRIES = 60
const CLI_TIMEOUT = "10"

def instance-running []: nothing -> bool {
    let lock = xdg config obsidian SingletonLock
    assert ($lock | str starts-with "/") $"obsidian-launch: no instance seen through ($lock) from another directory"
    let target = try { ^readlink $lock | str trim } catch { "" }
    $target != "" and ($"/proc/($target | split row "-" | last)" | path exists)
}

def restrict-state []: nothing -> string {
    # timeout takes 0 as no limit
    assert ($CLI_TIMEOUT =~ '^[1-9][0-9]*$') $"obsidian-launch: a hung cli never ends with a timeout of ($CLI_TIMEOUT)"
    ^timeout $CLI_TIMEOUT $OBSIDIAN plugins:restrict | complete | get stdout | str trim
}

# Ends with the app: the job dies with this process, and a second launch returns at once beside a first that did it.
def restrict-disable []: nothing -> nothing {
    mut state = ""
    assert ($WAIT_TRIES > 0) "obsidian-launch: never looks for the app"
    assert ($WAIT_TRIES > ($CLI_TIMEOUT | into int)) $"obsidian-launch: one hung cli call outlasts ($WAIT_TRIES) tries"

    for _ in 1..$WAIT_TRIES {
        if (instance-running) {
            $state = restrict-state
            if $state in [on off] { break }
        }
        sleep 1sec
    }

    if $state != on { return }
    let off = ^timeout $CLI_TIMEOUT $OBSIDIAN plugins:restrict off | complete

    if $off.exit_code != 0 {
        let reason = $off.stderr | str trim | default --empty $"exit ($off.exit_code)"
        assert ($reason != "") "obsidian-launch: a failure without a reason"
        notify obsidian "Obsidian kept restricted mode on" $"Community plugins stay off: ($reason)" | ignore
    }
}

def --wrapped main [...args]: nothing -> nothing {
    if ($args | get --optional 0) in ["-h" "--help"] {
        print "usage: obsidian-launch [args...]: start obsidian with restricted mode off, so its community plugins load"
        return
    }
    assert (($OBSIDIAN | path expand) != $SELF) "obsidian-launch: starts itself, not the app"
    assert ($OBSIDIAN | str starts-with "/") $"obsidian-launch: ($OBSIDIAN) from PATH may be this script's own link"
    assert (job list | is-empty) "obsidian-launch: a second waiter would race the first"

    job spawn { restrict-disable } | ignore
    ^$OBSIDIAN ...$args
}
