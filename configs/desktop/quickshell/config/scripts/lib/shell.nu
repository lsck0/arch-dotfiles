# Import through `path self | path expand | path dirname` so ~/.local/bin links reach it; other modules by repo path.

# the installed shell dir under XDG_CONFIG_HOME, never `path self`: a ~/.local/bin link runs this file from the
# checkout, where no shell instance runs, so IPC finds none and the pickers fall back to bemenu
export const SHELL_CONFIG = ($nu.default-config-dir | path dirname | path join quickshell)
const IPC_TIMEOUT = "3s"
const DOTFILES_DEFAULT = "projects/arch-dotfiles"
const PERCENT_MAX = 100
# an address on the internet, only to ask which interface reaches it
export const ROUTE_PROBE = "1.1.1.1"

# The dotfiles checkout: $DOTFILES (the session sets it), else the default clone under home; Paths.dotfiles in QML.
export def dotfiles-repo []: nothing -> path {
    $env.DOTFILES? | default ($nu.home-dir | path join $DOTFILES_DEFAULT)
}

# A path under an XDG base dir (config, data, cache, state, runtime), as dot's `xdg` in scripts/lib/state.nu, which
# the copied tree cannot import; an empty variable counts as unset, as in Paths.envDir.
export def xdg-path [kind: string, ...parts: string]: nothing -> path {
    let base = match $kind {
        config => ($env.XDG_CONFIG_HOME? | default --empty ($nu.home-dir | path join .config))
        data => ($env.XDG_DATA_HOME? | default --empty ($nu.home-dir | path join .local share))
        cache => ($env.XDG_CACHE_HOME? | default --empty ($nu.home-dir | path join .cache))
        state => ($env.XDG_STATE_HOME? | default --empty ($nu.home-dir | path join .local state))
        runtime => ($env.XDG_RUNTIME_DIR? | default --empty $"/run/user/(^id -u | str trim)")
        _ => (error make {msg: $"xdg-path: no base dir '($kind)'"})
    }

    $base | path join ...$parts
}

# The options link writes for the shell (prefs-config in mod.nu); {} when missing, so each key keeps its default.
export def prefs-load []: nothing -> record {
    try { open ($SHELL_CONFIG | path join prefs.json) | into record } catch { {} }
}

# The sounds option: false silences the alert and pomodoro chimes.
export def sounds-on []: nothing -> bool { (prefs-load | get --optional sounds) != false }

# The laptop panel's level; -c backlight, since without one brightnessctl falls back to the first led (numlock).
export def backlight-percent []: nothing -> int {
    let max = ^brightnessctl -c backlight -m max | into int
    if $max > 0 { (^brightnessctl -c backlight -m get | into int) * $PERCENT_MAX // $max } else { 0 }
}

# Sent as the app the shell shows through dnd (NotificationLogic.js ACTION_APP); a shown one still goes to history.
export def action-notify [
    glyph: string, title: string, body: string = "", --urgency: string = "low" # normal stays up longer, for a timer's end
    --app: string = "quickshell-action"
]: nothing -> nothing {
    ^notify-send -a $app -u $urgency -h $"string:lsck0-glyph:($glyph)" -- $title $body
}

# action-notify with buttons (actions: key to label), waiting until the toast closes: the key pressed, "" for none.
# on_shown gets the toast's id the moment it shows; image is the thumbnail file; open is the argv a click on the toast
# runs, from history too (lsck0-exec-argv).
export def action-ask [
    glyph: string, title: string, body: string, actions: record
    --image: string, --open: list<string>, --on-shown: closure, --app: string = "quickshell-action"
]: nothing -> string {
    let hints = [$"string:lsck0-glyph:($glyph)"]
        | append (if $image != null { [$"string:image-path:($image)"] } else { [] })
        | append (if $open != null { [$"string:lsck0-exec-argv:($open | to json --raw)"] } else { [] })
        | each {|hint| [-h $hint] } | flatten
    let buttons = $actions | items {|key, label| $"--action=($key)=($label)" }

    # -p prints the id first and flushes it, the key pressed follows on its own line once the toast closes
    try {
        ^notify-send -a $app -u low -p ...$hints ...$buttons -- $title $body
        | lines
        | each {|line| if ($line =~ '^\d+$') { if $on_shown != null { do $on_shown $line | ignore } } else { $line } }
        | get 0? | default ""
    } catch {|error| print -e $"notify-send: ($error.msg)"; "" }
}

# Bounded, so a shell that is down or hung never blocks the caller; a caller with a tighter budget passes --timeout.
export def shell-call [target: string, ...args: string, --timeout: string = $IPC_TIMEOUT] {
    ^timeout $timeout quickshell ipc -p $SHELL_CONFIG call $target ...$args
}

# The interface the route to the internet leaves by; null offline.
export def route-device []: nothing -> any {
    ^ip -j route get $ROUTE_PROBE | complete | get stdout | from json | get 0?.dev?
}

# Kills the workers still running and counts them; job kill refuses a job that has exited, a failed worker's or one
# ending between the list and the kill.
export def jobs-stop [workers: list<int>]: nothing -> int {
    let alive = job list | where id in $workers
    $alive | each {|job| try { job kill $job.id } } | ignore
    $alive | length
}

# mkdir -p, never nu's builtin, as dir-create in scripts/lib/state.nu, which the copied tree cannot import: nu's mkdir
# and cp set the umask to 0 and back, so a par-each or job thread beside them leaves files and children at umask 0.
export def dir-create [...dirs: path]: nothing -> nothing {
    let missing = $dirs | where { ($in | path type) != dir }
    if ($missing | is-not-empty) { ^mkdir -p -- ...$missing }
}

# Through a temp per writer, so a watcher never reads half a file and two writers never share one temp.
export def file-save-atomic [path: path]: any -> nothing {
    let body = $in
    dir-create ($path | path dirname)
    let temp = $"($path).($nu.pid).tmp"
    $body | save -f $temp
    mv -f $temp $path
}

export def json-save-atomic [value: record, path: path]: nothing -> nothing { $value | to json -r | file-save-atomic $path }

# A helper's progress for the shell: one JSON line on stdout, or {error} as the last one.
export def json-emit [line: record]: nothing -> nothing { print ($line | to json --raw) }

export def json-fail [message: string]: nothing -> nothing {
    json-emit {error: $message}
    exit 1
}

export def epoch-now []: nothing -> int { date now | into int | $in // 1_000_000_000 }

# systemd's OnCalendar form, in UTC so a dst change or a new timezone keeps the epoch
export def epoch-to-calendar [epoch: int]: nothing -> string {
    $epoch * 1_000_000_000 | into datetime | format date '%Y-%m-%d %H:%M:%S UTC'
}
