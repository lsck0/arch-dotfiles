#!/usr/bin/env -S nu --no-config-file
# lists-fetch ends once both lists exist, not at the quit timer, leaving no process; offline it ends with its instance.

use mod.nu [lists-fetch]

use std/assert

# a stand-in's quit timer: lists-fetch returning well before it proves the early end
const TIMER_S = 30
const EARLY_MAX = 10sec
const LISTS = [adblock-cache.dat blocked-hosts]

def stand-in [bin: path, data: path] {
    assert (($TIMER_S * 1sec) > $EARLY_MAX) "lists.test: the quit timer ends before the early end is over"
    let write = $LISTS | each {|f| $"echo list > ($data | path join $f)" } | str join "; "
    # the download's second: a fetch that gives up before any list exists returns ahead of it, its lists missing
    $"#!/bin/sh\nmkdir -p ($data)\nsleep 1\n($write)\nexec sleep ($TIMER_S)\n" | save --force ($bin | path join qutebrowser)
    ^chmod +x ($bin | path join qutebrowser)
}

def fetch-timed [work: path]: nothing -> duration {
    assert ($work | path join bin qutebrowser | path exists) "lists.test: no stand-in, the fetch would start the real qutebrowser"
    let start = date now
    with-env {PATH: ($env.PATH | prepend ($work | path join bin)), XDG_DATA_HOME: ($work | path join data)} {
        lists-fetch "7"
    }
    (date now) - $start
}

def main [] {
    # process-running sees the owner's own qutebrowser too, and lists-fetch then does nothing
    if (^pgrep -x qutebrowser | complete | get exit_code) == 0 {
        print "lists.test: a qutebrowser runs, lists-fetch would skip; not checked"
        return
    }
    let work = mktemp --directory --tmpdir dot-qutebrowser-test-XXXXXX
    let bin = $work | path join bin
    let data = $work | path join data qutebrowser
    mkdir $bin

    stand-in $bin $data
    let took = fetch-timed $work
    assert ($took < $EARLY_MAX) $"written lists: lists-fetch took ($took), wants under ($EARLY_MAX)"
    for f in $LISTS { assert ($data | path join $f | path exists) $"written lists: ($f) missing" }
    let left = ^pgrep -f $"sleep ($TIMER_S)" | complete | get stdout | lines
    let ours = $left | where {|p| (try { open --raw $"/proc/($p)/environ" } catch { "" }) | str contains $work }
    assert equal $ours [] "written lists: the stand-in outlived lists-fetch"

    rm --recursive --force $data
    "#!/bin/sh\nexit 0\n" | save --force ($bin | path join qutebrowser)
    let took = fetch-timed $work
    assert ($took < $EARLY_MAX) $"offline: lists-fetch took ($took) after its instance ended"
    rm --recursive --force $work
}
