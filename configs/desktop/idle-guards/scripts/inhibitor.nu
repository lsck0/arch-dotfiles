# logind's inhibitor locks as background jobs, for the guards beside this file; a lock ends with the script that took it

use std/assert

# a lock running this long was granted: a refusal ends systemd-inhibit in a moment
export const LOCK_SETTLE = 2sec

def lock-take [what: string, who: string, why: string]: nothing -> int {
    # systemd-inhibit takes a list joined by colons; here each lock is released on its own
    assert ($what !~ ":") $"inhibitor: ($what) are several locks in one"
    let holder = $nu.pid
    let job = job spawn {
        # a refusal is retried, and none of the retries may ask for a password
        (^systemd-inhibit --no-ask-password --mode=block $"--what=($what)" $"--who=($who)" $"--why=($why)"
            tail $"--pid=($holder)" --follow /dev/null) | complete | get stderr | job send 0 --tag (job id)
    }
    assert ($job > 0) $"inhibitor: ($what) held by the main thread's own id"
    $job
}

def lock-drop [what: string, job: int]: nothing -> nothing {
    assert ($job > 0) $"inhibitor: ($what) names the main thread, not its lock"
    # one that ended since the job list was read is released all the same
    try { job kill $job } catch { }
    assert ($job not-in (job list).id) $"inhibitor: ($what) released, its inhibitor ($job) runs on"
}

# Holds exactly the wanted locks: drops the others and takes again what was refused or died, logged once until it holds.
# Takes and returns {<what>: {job, taken, failing}}, {} to begin with; the main thread of the script calls it.
export def locks-hold [locks: record, wanted: list<string>, who: string, why: string]: nothing -> record {
    assert ($why | is-not-empty) $"inhibitor: ($who) gives no reason for holding ($wanted)"
    assert equal ($wanted | uniq) $wanted $"inhibitor: one lock wanted twice: ($wanted)"
    let running = (job list).id

    let ended = $locks | items {|what, lock| $lock | insert what $what } | where job not-in $running
    for lock in ($ended | where not failing) {
        let cause = try { job recv --tag $lock.job --timeout 0sec | str trim } catch { "" } | default --empty "no reason given"
        print --stderr $"($who): the ($lock.what) lock was refused or ended, taking it again until it holds: ($cause)"
    }

    for what in ($locks | columns | where $it not-in $wanted) {
        if $what not-in $ended.what? { lock-drop $what ($locks | get $what).job }
    }

    let held = $wanted | reduce --fold {} {|what, held|
        let lock = $locks | get --optional $what
        $held | insert $what (if $lock == null or $what in $ended.what? {
            {job: (lock-take $what $who $why), taken: (date now), failing: ($lock != null)}
        } else {
            $lock | update failing ($lock.failing and (date now) - $lock.taken < $LOCK_SETTLE)
        })
    }
    assert equal ($held | columns) $wanted $"inhibitor: ($who) holds other locks than it wants"
    $held
}
