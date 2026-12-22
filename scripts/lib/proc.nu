# Exit code, wait and toast helpers for checkout scripts; copies in dispatcher.d, /usr/local/bin, the lock dir keep their own.

# Whether argv ran and exited 0; its output is dropped.
export def --wrapped succeeds [...argv]: nothing -> bool {
    (do { run-external ...$argv } | complete).exit_code == 0
}

# A best-effort desktop notification: whether it was shown, false without notify-send or a notification daemon.
export def notify [app: string, title: string, body: string = "", --urgency: string = "normal"]: nothing -> bool {
    if (which notify-send | is-empty) { return false }
    succeeds notify-send -a $app -u $urgency -- $title $body
}

# Runs show unless file already holds digest, and records digest there once show returns true: shown, or nothing to
# show. A false (no notification daemon yet) leaves it unrecorded, so the next run tries again.
export def notify-on-change [file: path, digest: string, show: closure]: nothing -> nothing {
    let recorded = try { open --raw $file | str trim } catch { "" }
    if $digest == $recorded { return }
    if (do $show) { $digest | save --force $file }
}

# Whether condition holds within timeout, polled every interval and once more at the deadline.
export def wait-until [timeout: duration, interval: duration, condition: closure]: nothing -> bool {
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
    if ($browsers | is-not-empty) { ^kill -TERM ...$browsers | complete | ignore }

    if not (wait-until $exit_wait 1sec { not (succeeds pgrep -x $name) }) {
        error make {msg: $"($name) still running ($exit_wait) after TERM, not relaunched"}
    }

    run-external ...$relaunch
}

# Whether condition holds within tries attempts, backoff apart; no sleep after the last.
export def retry [tries: int, backoff: duration, condition: closure]: nothing -> bool {
    for attempt in 1..$tries {
        if (do $condition) { return true }
        if $attempt < $tries { sleep $backoff }
    }

    false
}
