# Exit code, wait and toast helpers for checkout scripts; copies in dispatcher.d, /usr/local/bin, the lock dir keep their own.

use std/assert

# pgrep -x compares a comm, of which the kernel keeps this much
const COMM_LENGTH_MAX = 15

# Whether argv ran and exited 0; its output is dropped.
export def --wrapped succeeds [...argv]: nothing -> bool {
    assert ($argv | is-not-empty) "succeeds: no command"
    (do { run-external ...$argv } | complete).exit_code == 0
}

# A best-effort desktop notification: whether it was shown, false without notify-send or a notification daemon.
export def notify [app: string, title: string, body: string = "", --urgency: string = "normal"]: nothing -> bool {
    assert ($urgency in [low normal critical]) $"notify: notify-send refuses the urgency ($urgency)"
    assert ($title != "") $"notify: ($app) shows a notification without a title"
    if (which notify-send | is-empty) { return false }
    succeeds notify-send -a $app -u $urgency -- $title $body
}

# Runs show unless file already holds digest, and records digest there once show returns true: shown, or nothing to
# show. A false (no notification daemon yet) leaves it unrecorded, so the next run tries again.
export def notify-on-change [file: path, digest: string, show: closure]: nothing -> nothing {
    # the file is read back trimmed, any other digest would never match and show again every run
    assert ($digest == ($digest | str trim)) $"notify-on-change: whitespace around the digest for ($file)"
    let recorded = try { open --raw $file | str trim } catch { "" }
    if $digest == $recorded { return }
    if (do $show) { $digest | save --force $file }
}

# Whether condition holds within timeout, polled every interval and once more at the deadline.
export def wait-until [timeout: duration, interval: duration, condition: closure]: nothing -> bool {
    assert ($interval > 0sec) $"wait-until: polls every ($interval), a busy loop"
    assert ($timeout >= 0sec) $"wait-until: a timeout of ($timeout)"
    let deadline = (date now) + $timeout

    while (date now) < $deadline {
        if (do $condition) { return true }
        sleep $interval
    }

    do $condition
}

# Restarts a CEF app: TERMs its browser pids, waits up to exit_wait for every process named name to go, then runs
# relaunch. Only the browser: a TERM to its zygote, gpu and renderer children trips a check that dumps core.
export def cef-relaunch [name: string, browsers: list<string>, relaunch: list<string>, exit_wait: duration]: nothing -> nothing {
    assert ($relaunch | is-not-empty) $"cef-relaunch: nothing brings ($name) back"
    assert ($browsers | all { $in =~ '^\d+$' }) $"cef-relaunch ($name): no pid among ($browsers | to nuon)"
    assert (($name | str length) in 1..$COMM_LENGTH_MAX) $"cef-relaunch: pgrep -x never sees '($name)'"
    if ($browsers | is-not-empty) { ^kill -TERM ...$browsers | complete | ignore }

    if not (wait-until $exit_wait 1sec { not (succeeds pgrep -x $name) }) {
        error make {msg: $"($name) still running ($exit_wait) after TERM, not relaunched"}
    }

    run-external ...$relaunch
}

# Whether condition holds within tries attempts, backoff apart; no sleep after the last.
export def retry [tries: int, backoff: duration, condition: closure]: nothing -> bool {
    # 1..0 is empty: no tries would report failure without asking
    assert ($tries >= 1) $"retry: ($tries) tries"
    assert ($backoff >= 0sec) $"retry: a backoff of ($backoff)"
    for attempt in 1..$tries {
        if (do $condition) { return true }
        if $attempt < $tries { sleep $backoff }
    }

    false
}
