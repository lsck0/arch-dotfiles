# Import through `path self | path expand | path dirname` so ~/.local/bin links reach it; other modules by repo path.

use std/assert

# the installed shell dir under XDG_CONFIG_HOME, never `path self`: a ~/.local/bin link runs this file from the
# checkout, where no shell instance runs, so IPC finds none and the pickers fall back to bemenu
export const SHELL_CONFIG = ($nu.default-config-dir | path dirname | path join quickshell)
const IPC_TIMEOUT = "3s"
const DOTFILES_DEFAULT = "projects/arch-dotfiles"
const PERCENT_MAX = 100
const URGENCIES = [low normal critical]
# past it an epoch overflows the nanoseconds of a datetime, so a value in milliseconds is caught here too
export const EPOCH_S_MAX = 9_223_372_036
# an address on the internet, only to ask which interface reaches it
export const ROUTE_PROBE = "1.1.1.1"

# The dotfiles checkout: $DOTFILES (the session sets it), else the default clone under home; Paths.dotfiles in QML.
export def dotfiles-repo []: nothing -> path {
    let repo = $env.DOTFILES? | default ($nu.home-dir | path join $DOTFILES_DEFAULT)
    assert ($repo | str starts-with "/") $"dotfiles-repo: '($repo)' is not absolute"
    $repo
}

# A path under an XDG base dir (config, data, cache, state, runtime), as dot's `xdg` in scripts/lib/state.nu, which
# the copied tree cannot import; an empty variable counts as unset, as in Paths.envDir.
export def xdg-path [kind: string, ...parts: string]: nothing -> path {
    assert ($parts | all {|p| not ($p | str starts-with "/") }) $"xdg-path: an absolute part drops the base: ($parts | to nuon)"
    assert ($parts | all {|p| ".." not-in ($p | path split) }) $"xdg-path: ($parts | to nuon) climbs out of the ($kind) dir"
    let base = match $kind {
        config => ($env.XDG_CONFIG_HOME? | default --empty ($nu.home-dir | path join .config))
        data => ($env.XDG_DATA_HOME? | default --empty ($nu.home-dir | path join .local share))
        cache => ($env.XDG_CACHE_HOME? | default --empty ($nu.home-dir | path join .cache))
        state => ($env.XDG_STATE_HOME? | default --empty ($nu.home-dir | path join .local state))
        runtime => ($env.XDG_RUNTIME_DIR? | default --empty $"/run/user/(^id -u | str trim)")
        _ => (error make {msg: $"xdg-path: no base dir '($kind)'"})
    }

    assert ($base | str starts-with "/") $"xdg-path: the ($kind) dir '($base)' is not absolute"
    $base | path join ...$parts
}

# The options link writes for the shell (prefs-config in mod.nu); {} when missing, so each key keeps its default.
export def prefs-load []: nothing -> record {
    try { open ($SHELL_CONFIG | path join prefs.json) | into record } catch { {} }
}

# The sounds option: false silences the alert and pomodoro chimes.
export def sounds-on []: nothing -> bool {
    let sounds = prefs-load | get --optional sounds
    assert (($sounds | describe) in [bool nothing]) $"sounds-on: prefs.json holds ($sounds | to nuon), no switch"
    $sounds != false
}

# The laptop panel's level; -c backlight, since without one brightnessctl falls back to the first led (numlock).
export def backlight-percent []: nothing -> int {
    let max = ^brightnessctl -c backlight -m max | into int
    let percent = if $max > 0 { (^brightnessctl -c backlight -m get | into int) * $PERCENT_MAX // $max } else { 0 }
    assert ($percent >= 0) $"backlight-percent: ($percent)"
    assert ($percent <= $PERCENT_MAX) $"backlight-percent: ($percent), the level is past its maximum ($max)"
    $percent
}

# Sent as the app the shell shows through dnd (NotificationLogic.js ACTION_APP); a shown one still goes to history.
export def action-notify [
    glyph: string, title: string, body: string = "", --urgency: string = "low" # normal stays up longer, for a timer's end
    --app: string = "quickshell-action"
]: nothing -> nothing {
    assert ($urgency in $URGENCIES) $"action-notify: urgency ($urgency), want one of ($URGENCIES | str join ' ')"
    assert ($app != "") "action-notify: no app name, the shell would not tell it from a program's notification"
    assert (($glyph | str length --grapheme-clusters) <= 1) $"action-notify: '($glyph)' is no single glyph"
    ^notify-send -a $app -u $urgency -h $"string:lsck0-glyph:($glyph)" -- $title $body
}

# action-notify with buttons (actions: key to label), waiting until the toast closes: the key pressed, "" for none.
# on_shown gets the toast's id the moment it shows; image is the thumbnail file; open is the argv a click on the toast
# runs, from history too (lsck0-exec-argv).
export def action-ask [
    glyph: string, title: string, body: string, actions: record
    --image: string, --open: list<string>, --on-shown: closure, --app: string = "quickshell-action"
]: nothing -> string {
    assert ($actions | is-not-empty) $"action-ask: no action to wait for, ($title) wants action-notify"
    let keys = $actions | columns
    assert ($keys | all {|key| not ($key | str contains "=") }) $"action-ask: notify-send splits a key at its =: ($keys | to nuon)"
    assert ($keys | all {|key| $key !~ '^\d+$' }) $"action-ask: a key of digits reads as the toast's id: ($keys | to nuon)"
    assert ($image == null or ($image | str starts-with "/")) $"action-ask: the thumbnail ($image) is not absolute"
    assert ($open == null or ($open | is-not-empty)) "action-ask: open is an empty command"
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
    } catch {|error| print --stderr $"notify-send: ($error.msg)"; "" }
}

# Bounded, so a shell that is down or hung never blocks the caller; a caller with a tighter budget passes --timeout.
export def shell-call [target: string, ...args: string, --timeout: string = $IPC_TIMEOUT] {
    assert ($target =~ '^[\w.-]+$') $"shell-call: '($target)' is no IPC target"
    assert ($args | is-not-empty) $"shell-call: no function named for ($target)"
    assert ($timeout =~ '^[\d.]*[1-9][\d.]*s?$') $"shell-call: a timeout of '($timeout)' never ends the call"
    ^timeout $timeout quickshell ipc -p $SHELL_CONFIG call $target ...$args
}

# The interface the route to the internet leaves by; null offline.
export def route-device []: nothing -> any {
    assert ($ROUTE_PROBE =~ '^\d+(\.\d+){3}$') $"route-device: ($ROUTE_PROBE) is no address, ip would not resolve it"
    ^ip -j route get $ROUTE_PROBE | complete | get stdout | from json | get 0?.dev?
}

# Kills the workers still running and counts them; job kill refuses a job that has exited, a failed worker's or one
# ending between the list and the kill.
export def jobs-stop [workers: list<int>]: nothing -> int {
    assert ($workers | all {|id| $id > 0 }) $"jobs-stop: ($workers | to nuon) holds the main job"
    assert (($workers | uniq | length) == ($workers | length)) $"jobs-stop: a worker listed twice counts twice: ($workers | to nuon)"
    let alive = job list | where id in $workers
    $alive | each {|job| try { job kill $job.id } } | ignore
    $alive | length
}

# mkdir -p, never nu's builtin, as dir-create in scripts/lib/state.nu, which the copied tree cannot import: nu's mkdir
# and cp set the umask to 0 and back, so a par-each or job thread beside them leaves files and children at umask 0.
export def dir-create [...dirs: path]: nothing -> nothing {
    let missing = $dirs | where { ($in | path type) != dir }
    assert ("" not-in $missing) "dir-create: an empty path"
    if ($missing | is-not-empty) { ^mkdir -p -- ...$missing }
    assert ($dirs | all { ($in | path type) == dir }) $"dir-create: not all made: ($dirs | to nuon)"
}

# Through a temp per writer, so a watcher never reads half a file and two writers never share one temp.
export def file-save-atomic [path: path]: any -> nothing {
    let body = $in
    dir-create ($path | path dirname)
    assert ($body != null) $"file-save-atomic: nothing to write to ($path)"
    assert (($path | path type) != dir) $"file-save-atomic: ($path) is a dir, mv would put the file inside it"
    let temp = $"($path).($nu.pid).tmp"
    $body | save -f $temp
    mv -f $temp $path
    assert (not ($temp | path exists)) $"file-save-atomic: ($temp) left behind"
}

export def json-save-atomic [value: record, path: path]: nothing -> nothing {
    assert (($path | path parse).extension == json) $"json-save-atomic: ($path) is no .json file"
    assert ($value | is-not-empty) $"json-save-atomic: an empty record for ($path)"
    $value | to json -r | file-save-atomic $path
}

# A helper's progress for the shell: one JSON line on stdout, or {error} as the last one.
export def json-emit [line: record]: nothing -> nothing {
    assert ($line | is-not-empty) "json-emit: an empty line tells the shell nothing"
    let text = $line | to json --raw
    assert (not ($text | str contains "\n")) $"json-emit: the shell parses line by line, this is several: ($text)"
    print $text
}

export def json-fail [message: string]: nothing -> nothing {
    assert ($message != "") "json-fail: no reason given"
    json-emit {error: $message}
    exit 1
}

export def epoch-now []: nothing -> int { date now | into int | $in // 1_000_000_000 }

# systemd's OnCalendar form, in UTC so a dst change or a new timezone keeps the epoch
export def epoch-to-calendar [epoch: int]: nothing -> string {
    assert ($epoch > 0) $"epoch-to-calendar: ($epoch)"
    assert ($epoch <= $EPOCH_S_MAX) $"epoch-to-calendar: ($epoch) is not in seconds"
    $epoch * 1_000_000_000 | into datetime | format date '%Y-%m-%d %H:%M:%S UTC'
}
