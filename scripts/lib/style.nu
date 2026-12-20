# dot's terminal look: colours on a terminal (DOT_COLOR=1 forces them, NO_COLOR or DOT_COLOR=0 drops them), and a
# live progress line drawn straight on /dev/tty, so a piped stdout and the logs stay plain.

# an action's word or a log level: its colour (nu's ansi names). Calm on purpose: colour marks only what adds, changes
# or removes something and what went wrong; every other word stays the terminal's own colour.
const ROLES = {
    create: green, enable: green, update: yellow, disable: yellow, keep: yellow, remove: red, unmerge: red, mask: red
    forget: dark_gray, skip: dark_gray, tag: dark_gray, dim: dark_gray
    header: attr_bold, warn: yellow, error: red, ok: green
}
const SPINNER = ["|" "/" "-" "\\"]
const BAR_WIDTH = 24
const BAR_DONE = "="
const BAR_HEAD = ">"
const BAR_TODO = " "
const RUNNING_SHOWN = 3
const ERASE_LINE = "\r\e[2K"
const TTY = "/dev/tty"

export def style-on []: nothing -> bool {
    match ($env.DOT_COLOR? | default "") {
        "1" => true
        "0" => false
        _ => (($env.NO_COLOR? | is-empty) and (is-terminal --stdout))
    }
}

# text in role's colour, plain when styling is off or the role is unknown
export def styled [role: string, text: string]: nothing -> string {
    let colour = $ROLES | get --optional $role
    if $colour == null or not (style-on) { return $text }
    $"(ansi $colour)($text)(ansi reset)"
}

# an action line `<kind> <target>...`: its kind word coloured, indented notes dim
export def style-line [line: string]: nothing -> string {
    if not (style-on) { return $line }
    if ($line | str starts-with " ") { return (styled dim $line) }
    let parts = $line | split row --number 2 " "
    if ($parts.0 not-in $ROLES) { return $line }
    $"(styled $parts.0 $parts.0) ($parts | get --optional 1 | default '')"
}

export def style-lines [text: string]: nothing -> string {
    $text | lines | each { style-line $in } | str join "\n"
}

# whether a progress line can be drawn: a controlling terminal this run may write to, styling on
export def progress-on []: nothing -> bool {
    ($env.DOT_PROGRESS? | default "1") != "0" and (style-on) and (try { "" | save --append $TTY; true } catch { false })
}

# one frame: spinner, bar, count, the running modules and the time since start; tick picks the spinner frame
export def progress-draw [done: int, total: int, running: list<string>, start: datetime, tick: int]: nothing -> nothing {
    let width = if $total == 0 { 0 } else { $done * $BAR_WIDTH // $total }
    let head = if $width < $BAR_WIDTH { $BAR_HEAD } else { "" }
    let bar = ("" | fill --width $width --character $BAR_DONE) + $head
    let todo = "" | fill --width ($BAR_WIDTH - ($bar | str length)) --character $BAR_TODO
    let shown = $running | first $RUNNING_SHOWN | str join ", "
    let more = if ($running | length) > $RUNNING_SHOWN { $" +(($running | length) - $RUNNING_SHOWN)" } else { "" }
    let elapsed = $"(((date now) - $start) / 1sec | math floor)s"
    let spin = $SPINNER | get ($tick mod ($SPINNER | length))
    let line = $"(styled dim $spin) [($bar)($todo)] ($done)/($total) (styled dim $elapsed) (styled dim $shown)($more)"
    try { $"($ERASE_LINE)($line)" | save --append $TTY }
}

export def progress-clear []: nothing -> nothing {
    try { $ERASE_LINE | save --append $TTY }
}
