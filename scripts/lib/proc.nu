# Exit code and toast helpers for checkout scripts; copies in dispatcher.d, /usr/local/bin, the lock dir keep their own.

# Whether argv ran and exited 0; its output is dropped.
export def --wrapped succeeds [...argv]: nothing -> bool {
    (do { run-external ...$argv } | complete).exit_code == 0
}

# A best-effort desktop notification: whether it was shown, false without notify-send or a notification daemon.
export def notify [app: string, title: string, body: string = "", --urgency: string = "normal"]: nothing -> bool {
    if (which notify-send | is-empty) { return false }
    succeeds notify-send -a $app -u $urgency -- $title $body
}
