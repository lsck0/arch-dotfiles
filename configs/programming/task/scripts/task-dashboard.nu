#!/usr/bin/env -S nu --no-config-file

const LIB = path self | path expand | path dirname --num-levels 5 | path join scripts lib
use std/assert
use ($LIB | path join state.nu) [xdg command-exists]

const HUMAN_TASKRC = [task taskrc]
const AGENT_DB_GLOB = "projects/*/tasks/.taskrc"
const READY_LIMIT = 10
const AGING_LIMIT = 10
const GITHUB_LIMIT = 15
const AGENT_DESC_MAX = 50
const PROJECT_TOP_TASKS = 2
const ACTIVE_TAG_LIMIT = 3
const BUGWARRIOR_TAG = "github"
const BUGWARRIOR_UDA = "githuburl"
const HUMAN_INPUT_TAGS = [human-clarification-needed human-review-ready]
# the two tabs of work waiting on a human: tag words on own tasks, the agent tickets' kind, the headings
const HUMAN_TABS = {
    Review: {words: [review approval], kind: review, tasks: "TASKS NEEDING REVIEW", agents: "AGENT PRS AWAITING REVIEW"}
    Clarify: {
        words: [needs-human clarification], kind: clarify
        tasks: "TASKS NEEDING CLARIFICATION (needs human input)", agents: "AGENT TICKETS NEEDING YOU"
    }
}
const SECONDS_PER_DAY = 86400
const SECONDS_PER_HOUR = 3600
const SECONDS_PER_MINUTE = 60

const REDRAW_INTERVAL = 1sec
const FAST_REFRESH = 5sec
const SLOW_REFRESH = 30sec
const COLUMN_RATIO = 0.5
const COLUMN_PAD = 3
const MIN_HEIGHT = 10
const MIN_WIDTH = 50
# the width of a plain tty: every tab and key has to show there
const TTY_WIDTH = 80
const TTY_HEIGHT = 24
const BAR_PROJECT_W = 6
const BAR_TIME_W = 8
const STYLES = {normal: "", dim: "\e[38;5;245m", bold: "\e[1m", reverse: "\e[7m"}
const TABS = [Dashboard Review Clarify Due GitHub Agents Burndown]
const FOOTER_KEYS = "Tab h l: tabs  j k: scroll  r: refresh  q: quit"
const SCREEN_ENTER = "\e[?1049h\e[?25l"
const SCREEN_LEAVE = "\e[?25h\e[?1049l"

# The constants against each other: a slip in them draws a broken screen without an error.
def constants-check []: nothing -> nothing {
    let human = $HUMAN_TABS | values
    let words = $human | get words | flatten
    let left_w = ($MIN_WIDTH * $COLUMN_RATIO | into int) - $COLUMN_PAD
    let right_w = $MIN_WIDTH - $left_w - 2 * $COLUMN_PAD - 1
    let tab_bar = $TABS | enumerate | each { $" ($in.index + 1):($in.item) " } | str join

    assert equal ($TABS | uniq) $TABS "TABS: two tabs with one name show the same lines"
    assert equal $TABS.0 Dashboard "TABS: frame draws the first tab as the dashboard, whatever its name"
    assert (($TABS | length) <= 9) $"TABS: a digit key reaches 9 of the ($TABS | length) tabs"
    assert (($tab_bar | str length) < $TTY_WIDTH) $"TABS: the bar cuts tabs off at ($TTY_WIDTH) columns: ($tab_bar)"
    assert (($" 1-9 ($FOOTER_KEYS)" | str length) < $TTY_WIDTH) $"FOOTER_KEYS: cut off at ($TTY_WIDTH) columns"

    assert ($HUMAN_TABS | columns | all { $in in $TABS }) "HUMAN_TABS: work waiting on me has no tab"
    assert equal ($human.kind | uniq) $human.kind "HUMAN_TABS: two tabs list the same agent tickets"
    assert equal ($words | uniq) $words "HUMAN_TABS: a tag word puts one task into two tabs"
    assert equal ($words | str lowercase) $words "HUMAN_TABS: human-items lowercases the tags, this word never matches"
    assert ("human-answered" not-in $HUMAN_INPUT_TAGS) "HUMAN_INPUT_TAGS: an answered ticket would wait on me again"

    assert ($left_w >= $BAR_TIME_W + 7) $"COLUMN_RATIO: ($left_w) columns on the left hold no task"
    assert ($right_w >= $BAR_TIME_W + 8) $"BAR_TIME_W: no room for a name in ($right_w) columns"
    assert ($right_w >= $BAR_PROJECT_W + 7) $"BAR_PROJECT_W: no room for a name in ($right_w) columns"
    assert ($MIN_HEIGHT > 4) $"MIN_HEIGHT: tab bar, rule and footer leave no line of ($MIN_HEIGHT)"
    assert ($AGENT_DESC_MAX > 3) "AGENT_DESC_MAX: truncate has no room for its dots"

    assert ($MIN_WIDTH <= $TTY_WIDTH) $"MIN_WIDTH: a tty of ($TTY_WIDTH) columns counts as too small"
    assert ($MIN_HEIGHT <= $TTY_HEIGHT) $"MIN_HEIGHT: a tty of ($TTY_HEIGHT) lines counts as too small"
    assert ($AGING_LIMIT > 0) "AGING_LIMIT: the oldest tasks are never listed"
    assert ($GITHUB_LIMIT > 0) "GITHUB_LIMIT: the page counts the issues and shows none"
    assert ($BUGWARRIOR_UDA | str starts-with $BUGWARRIOR_TAG) "BUGWARRIOR_UDA: another service's field than the tag's"

    assert ($REDRAW_INTERVAL <= $FAST_REFRESH) "FAST_REFRESH: refreshed more often than drawn"
    assert ($FAST_REFRESH < $SLOW_REFRESH) "SLOW_REFRESH: the slow half runs as often as the fast one"
    assert equal $SECONDS_PER_DAY (24 * $SECONDS_PER_HOUR) "SECONDS_PER_DAY: not 24 hours"
    assert equal $SECONDS_PER_HOUR (60 * $SECONDS_PER_MINUTE) "SECONDS_PER_HOUR: not 60 minutes"

    assert equal $STYLES.normal "" "STYLES: normal text is styled"
    assert ($STYLES | reject normal | values | all { $in =~ '^\e\[[0-9;]+m$' }) "STYLES: not a colour sequence, it moves the cursor"
    assert ([(priority-style {priority: H}) (priority-style {priority: L})] | uniq | length | $in == 2) "priority-style: H and L look the same"
    assert equal (one-line "a\n  b ") "a b" "one-line: a line break in a description would overwrite the next row"
    assert ($SCREEN_ENTER | str contains "\e[?1049h") "SCREEN_ENTER: draws over the shell's own screen"
    assert ($SCREEN_LEAVE | str contains "\e[?1049l") "SCREEN_LEAVE: the terminal stays on the alternate screen"
    assert ($SCREEN_LEAVE | str contains "\e[?25h") "SCREEN_LEAVE: the terminal's cursor stays hidden"
    assert (not ($AGENT_DB_GLOB | str starts-with "/")) "AGENT_DB_GLOB: path join drops the home dir before it"
}

def --wrapped capture [...argv: string]: nothing -> string {
    assert ($argv | is-not-empty) "capture: no command"
    do { ^$argv.0 ...($argv | skip 1) } | complete | get stdout | str trim --right --char "\n"
}

def run-json [...argv: string]: nothing -> list {
    assert ("export" in $argv) $"run-json: ($argv | str join ' ') prints a report, not json"
    try { capture ...$argv | from json | default [] } catch { [] }
}

def tasks-fetch [...filters: string]: nothing -> list {
    assert ("export" not-in $filters) "tasks-fetch: taskwarrior takes the first export as the command, the second as a filter"
    if (command-exists task) { run-json task rc.verbose=nothing ...$filters export } else { [] }
}

def report [...args: string, --plain]: nothing -> string {
    assert ($args | is-not-empty) "report: taskwarrior would run its default command"
    assert ("export" not-in $args) "report: export prints json, tasks-fetch reads that"
    capture task rc.verbose=nothing $"rc._forcecolor=(if $plain { 'off' } else { 'on' })" ...$args
}

def one-line [text: string]: nothing -> string { $text | str trim | split row --regex '\s+' | str join " " }

def desc-of [task: record]: nothing -> string { one-line ($task.description? | default "") }

def tags-of [task: record]: nothing -> list<string> { $task.tags? | default [] }

def local-date [stamp: any]: nothing -> any {
    if $stamp == null { null } else { $stamp | into datetime | date to-timezone local | format date "%F" }
}

def today []: nothing -> string {
    let day = date now | format date "%F"
    assert ($day =~ '^\d{4}-\d\d-\d\d$') $"today: ($day) does not sort as a date"
    $day
}

def is-ready [task: record]: nothing -> bool {
    $task.status? == pending and ($task.wait? == null or ($task.wait | into datetime) <= (date now))
}

def agent-db [taskrc: path]: nothing -> record {
    assert equal ($taskrc | path basename) .taskrc $"agent-db: ($taskrc) is no taskrc"
    assert equal ($taskrc | path dirname | path basename) tasks $"agent-db: ($taskrc) names the wrong project"
    let root = $taskrc | path dirname --num-levels 2
    let name = $root | path basename

    # a cloned repo's taskrc can alias export to execute: never load it, only read its data dir
    let data = $taskrc | path dirname | path join .task

    let export = with-env {TASKRC: /dev/null} {
        do { ^task $"rc.data.location=($data)" rc.hooks=0 rc.verbose=nothing export } | complete
    }

    let all = try { $export.stdout | from json } catch { null }
    if $export.exit_code != 0 or $all == null { return {name: $name, note: "(unreadable db)"} }

    let open = $all | where { $in.status? == pending and "agent-task" in (tags-of $in) }
    if ($open | is-empty) { return {name: $name, note: "(no open agent tickets)"} }

    let gated = $open | where {|t| tags-of $t | any { $in in $HUMAN_INPUT_TAGS } }
    let waiting = $gated | where { "human-answered" not-in (tags-of $in) }
    let short = {|t| truncate (one-line $t.description) $AGENT_DESC_MAX }
    let annotations = {|t| $t.annotations? | default [] | get description }

    let project = {
        name: $name
        note: ""
        open: ($open | length)
        stages: ($open | each { tags-of $in | where { str starts-with stage- } | get --optional 0 | default "stage--" }
            | str substring 6.. | uniq --count | sort-by value | each { $"($in.value):($in.count)" } | str join " ")
        clarify: ($waiting | where { "human-clarification-needed" in (tags-of $in) } | each {|t|
            let annotated = do $annotations $t | where { str contains tasks/context/questions/ } | get --optional 0
            let link = if $annotated != null { $annotated | split row "context: " | last } else {
                glob ($root | path join tasks context questions $"($t.uuid | str substring 0..<8)-*.md") | sort
                | get --optional 0 | if $in == null { null } else { $in | path relative-to $root }
            }

            {id: $t.id, desc: (do $short $t), link: $link}
        })
        review: ($waiting | where { "human-review-ready" in (tags-of $in) } | each {|t|
            let notes = do $annotations $t
            let pr = $notes | where { ($in | str starts-with "pr: ") or ($in | str contains /pull/) } | get --optional 0
            # a repo where agents never commit hands over a working tree instead (l-agent-task-db's tree: annotation)
            let tree = $notes | where { $in | str starts-with "tree: " } | get --optional 0
            let link = if $pr != null { $pr | split row "pr: " | last } else if $tree != null { $"working tree: ($tree | str substring 6..)" }

            {id: $t.id, desc: (do $short $t), link: $link}
        })
        answered: ($gated | where { "human-answered" in (tags-of $in) } | length)
    }

    assert equal ($project.answered + ($waiting | length)) ($gated | length) $"agent-db: a gated ticket of ($name) is lost"
    (assert (($project.clarify | length) + ($project.review | length) >= ($waiting | length))
        $"agent-db: a tag of HUMAN_INPUT_TAGS has no list, tickets of ($name) wait unseen")
    $project
}

def agent-dbs []: nothing -> list<record> {
    let projects = glob ($nu.home-dir | path join $AGENT_DB_GLOB) | sort | each { agent-db $in }
    assert ($projects | all { ($in.note == "") == ("open" in $in) }) "agent-dbs: a project has either tickets or a note why not"
    $projects
}

def github-issues [tasks: list]: nothing -> list {
    $tasks | where { $in.status? == pending }
    | where { ($in | get --optional $BUGWARRIOR_UDA | is-not-empty) or $BUGWARRIOR_TAG in (tags-of $in) }
    | sort-by { $in.project? | default "" } { $in.githubnumber? | default 0 }
}

def by-due-day [tasks: list, compare: closure]: nothing -> list {
    let day = today
    $tasks | where {|t| (is-ready $t) and $t.due? != null and (do $compare (local-date $t.due) $day) } | sort-by due
}

def aging [tasks: list]: nothing -> list {
    $tasks | where { is-ready $in } | sort-by { $in.entry? | default "" } | first $AGING_LIMIT
}

def next-up [state: record]: nothing -> list {
    let active = $state.active | get --optional uuid
    $state.tasks | where { (is-ready $in) and $in.start? == null and $in.uuid? not-in $active }
    | sort-by --reverse { $in.urgency? | default 0 }
}

def project-stats [tasks: list]: nothing -> list {
    let stats = $tasks | where { $in.project? | is-not-empty } | group-by project | items {|name, rows|
        let pending = $rows | where status == pending

        {
            name: $name
            pending: ($pending | length)
            completed: ($rows | where status == completed | length)
            top: ($pending | sort-by --reverse { $in.urgency? | default 0 } | first $PROJECT_TOP_TASKS)
        }
    } | where { $in.pending + $in.completed > 0 } | sort-by { -1 * $in.pending } name

    let counted = $stats | each { $in.pending + $in.completed } | append 0 | math sum
    assert ($counted <= ($tasks | length)) $"project-stats: ($counted) tasks counted of ($tasks | length)"
    $stats
}

def time-totals [entries: list]: nothing -> list {
    $entries | where start? != null | each {|e|
        let stop = if $e.end? == null { date now } else { $e.end | into datetime }
        let name = tags-of $e | str join ", " | if $in == "" { "(untagged)" } else { $in }

        {name: $name, secs: (($stop - ($e.start | into datetime)) / 1sec)}
    } | group-by name | items {|name, rows| {name: $name, secs: ($rows.secs | math sum)} } | sort-by --reverse secs
}

def refresh-slow [state: record]: nothing -> record {
    let fresh = {
        tasks: (tasks-fetch)
        week: (if (command-exists timew) { run-json timew export :week } else { [] })
        burndown: (if (command-exists task) { report burndown.daily --plain } else { "" })
        agents: (agent-dbs)
        slow_at: (date now)
        updated: (date now | format date "%H:%M:%S")
    }

    assert ($fresh | columns | all { $in in $state }) "refresh-slow: a field tui does not start with"
    assert ($fresh.slow_at > $state.slow_at) "refresh-slow: the next loop would refresh again"
    $state | merge $fresh
}

def refresh-fast [state: record]: nothing -> record {
    let latest = if (command-exists timew) { run-json timew export @1 } else { [] }

    let fresh = {
        active: (tasks-fetch +ACTIVE)
        timer: ($latest | get --optional 0 | if $in != null and $in.end? == null { $in })
        fast_at: (date now)
    }

    assert ($fresh.fast_at > $state.fast_at) "refresh-fast: the next loop would refresh again"
    assert ($fresh | columns | all { $in in $state }) "refresh-fast: a field tui does not start with"
    $state | merge $fresh
}

def line [text: string, style: string = normal]: nothing -> record {
    assert ($style in $STYLES) $"line: no style ($style)"
    {s: $text, style: $style}
}

def or-none [rows: list]: nothing -> list { if ($rows | is-empty) { [(line "  (none)" dim)] } else { $rows } }

def lines-github [issues: list, limit: int]: nothing -> list {
    let lines = $issues | first $limit | each {|t|
        let repo = [$t.githubrepo? $t.project? "-"] | where { is-not-empty } | first
        let ref = if ($t.githubnumber? | is-empty) { $repo } else { $"($repo)#($t.githubnumber | into int)" }
        let title = [$t.githubtitle? $t.description? ""] | where { is-not-empty } | first | str trim

        line $"  #($t.id | fill -w 4) ($ref | fill -w 28) ($title)"
    } | append (if ($issues | length) > $limit { line $"  ... and (($issues | length) - $limit) more" dim })

    assert (($lines | length) <= $limit + 1) $"lines-github: ($lines | length) lines at a limit of ($limit)"
    assert (($lines | is-empty) == ($issues | is-empty)) $"lines-github: nothing says that ($issues | length) issues are left out"
    $lines
}

def lines-agent-flow [projects: list]: nothing -> list {
    if ($projects | is-empty) { return [(line "  (no agent task dbs under ~/projects)" dim)] }
    let lines = $projects | each {|p|
        if $p.note != "" { return [(line $"  ($p.name): ($p.note)" dim)] }
        [(line $"  ($p.name): ($p.open) open  [($p.stages)]")]
        | append ($p.clarify | each {|c|
            [(line $"      NEEDS YOU: #($c.id) ($c.desc)" bold)]
            | append (if $c.link != null { line $"                 -> ($c.link)" dim })
        } | flatten)
        | append ($p.review | each {|r|
            [
                (line $"      REVIEW: #($r.id) ($r.desc)" bold)
                (line $"                 -> ($r.link | default '(no PR or tree annotated)')" dim)
            ]
        } | flatten)
        | append (if $p.answered > 0 { line $"      \(($p.answered) answered, awaiting agent\)" dim })
    } | flatten

    assert (($lines | length) >= ($projects | length)) "lines-agent-flow: a project has no line"
    $lines
}

def heading [text: string]: nothing -> string {
    assert ($text | is-not-empty) "heading: no text"
    assert ($text !~ '\n') $"heading: more than one line: ($text)"
    let line = $">> ($text)"
    if (command-exists gum) { capture gum style --bold --foreground 6 $line } else { $line }
}

def section [title: string, body: string]: nothing -> list<string> {
    [(heading $title) (if ($body | str trim) == "" { "  (none)" } else { $body })]
}

def page []: nothing -> string {
    let title = $"TASK DASHBOARD // (date now | format date '%Y-%m-%d %H:%M')"
    let banner = if (command-exists gum) {
        capture gum style --border double --border-foreground 5 --padding "0 2" --bold --foreground 6 $title
    } else { $title }

    if not (command-exists task) { return ([$banner "  taskwarrior not installed"] | str join "\n") }

    # bare timew exits 1 and says so on stdout when nothing is tracked
    let timer = if (command-exists timew) {
        let tracked = do { ^timew } | complete
        if $tracked.exit_code != 0 { "  (no active timer)" } else { $tracked.stdout | str trim --right --char "\n" }
    }

    let active = [$timer (report +ACTIVE)] | where { is-not-empty } | str join "\n"
    let issues = lines-github (github-issues (tasks-fetch)) $GITHUB_LIMIT | get s | str join "\n"

    [
        $banner
        ...(section "ACTIVE (being worked now)" $active)
        ...(section OVERDUE (report +OVERDUE))
        ...(section "DUE TODAY" (report due:today))
        ...(section "UPCOMING (ready)" (report $"limit:($READY_LIMIT)" ready))
        ...(section "AGING (oldest pending)" (report $"limit:($AGING_LIMIT)" aging))
        ...(section "GITHUB ISSUES (bugwarrior)" $issues)
        ...(section PROJECTS (report summary))
        ...(section "BURNDOWN (daily)" (report burndown.daily))
        ...(if (command-exists timew) { section "TIME THIS WEEK" (capture timew summary :week) } else { [] })
        (heading "AGENT FLOW (per project)")
        (lines-agent-flow (agent-dbs) | get s | str join "\n")
    ] | where { is-not-empty } | str join "\n"
}

def put [y: int, x: int, text: string, style: string = normal]: nothing -> record {
    assert ($y >= 0) $"put: ($text) goes above the screen, to line ($y)"
    assert ($x >= 0) $"put: ($text) starts left of the screen, at ($x)"
    assert ($style in $STYLES) $"put: no style ($style)"
    {y: $y, x: $x, s: $text, style: $style}
}

def truncate [text: string, width: int]: nothing -> string {
    let cut = if ($text | str length -g) <= $width { $text } else if $width > 3 {
        $"($text | str substring -g 0..<($width - 3))..."
    } else { $text | str substring -g 0..<([$width 0] | math max) }

    assert (($cut | str length -g) <= ([$width 0] | math max)) $"truncate: ($cut) is wider than ($width)"
    $cut
}

def bar [filled: int, total: int]: nothing -> string {
    assert ($filled >= 0) $"bar: ($filled) of ($total) filled"
    assert ($filled <= $total) $"bar: ($filled) of ($total) filled, it runs into the next column"
    let cells = ("" | fill -c "=" -w $filled) + ("" | fill -c "." -w ($total - $filled))
    assert equal ($cells | str length) $total $"bar: ($cells) is not ($total) wide"
    $cells
}

def elapsed [start: any]: nothing -> string {
    if $start == null { return "" }

    let secs = (date now) - ($start | into datetime) | $in / 1sec | into int
    let days = $secs // $SECONDS_PER_DAY
    let pad = {|n| $n | fill -a r -c 0 -w 2 }
    let hours = $secs mod $SECONDS_PER_DAY // $SECONDS_PER_HOUR
    let minutes = $secs mod $SECONDS_PER_HOUR // $SECONDS_PER_MINUTE
    # a start in the future gives negative seconds: `//` and `mod` round down, so the clock still holds
    assert ($hours in 0..23) $"elapsed: ($hours) hours beside ($days) days"
    assert ($minutes in 0..59) $"elapsed: ($minutes) minutes beside ($hours) hours"
    let seconds = $secs mod $SECONDS_PER_MINUTE
    (assert equal ($days * $SECONDS_PER_DAY + $hours * $SECONDS_PER_HOUR + $minutes * $SECONDS_PER_MINUTE + $seconds) $secs
        $"elapsed: the parts are not ($secs) seconds")
    let clock = $"($hours):(do $pad $minutes):(do $pad $seconds)"

    match $days { 0 => $clock, 1 => $"1 day, ($clock)", _ => $"($days) days, ($clock)" }
}

def hours [secs: number]: nothing -> string {
    let s = $secs | into int
    let minutes = $s mod $SECONDS_PER_HOUR // $SECONDS_PER_MINUTE
    assert ($minutes in 0..59) $"hours: ($minutes) minutes in ($secs) seconds"
    $"($s // $SECONDS_PER_HOUR):($minutes | fill -a r -c 0 -w 2)"
}

def due-relative [task: record]: nothing -> string {
    if $task.due? == null { return "" }

    # round, not truncate: across a DST boundary the gap between local midnights is 23h or 25h
    let due = local-date $task.due
    let day = today
    let days = (($due | into datetime) - ($day | into datetime)) / 1day | math round | into int
    assert (($days < 0) == ($due < $day)) $"due-relative: ($days) days to ($due), the Due tab sorts it the other way"

    match $days {
        -1 => "yesterday"
        0 => "today"
        1 => "tomorrow"
        $d if $d < -1 => $"(-1 * $d)d ago"
        $d => $"in ($d)d"
    }
}

def age [task: record]: nothing -> string {
    if $task.entry? == null { "" } else { $"(((date now) - ($task.entry | into datetime)) / 1day | into int)d" }
}

def priority-style [task: record]: nothing -> string {
    match $task.priority? { "H" => "bold", "L" => "dim", _ => "normal" }
}

def urgency [task: record]: nothing -> string { $task.urgency? | default 0 | into float | into string --decimals 1 }

# A bold row: text on the left, cut to leave room for `right`, flush against the right edge.
def put-row [y: int, x: int, w: int, text: string, right: string]: nothing -> list<record> {
    let right_w = $right | str length
    assert ($w > 0) $"put-row: a row ($w) wide"
    [(put $y $x (truncate $text ($w - $right_w - 2)) bold) (put $y ($x + $w - $right_w) $right bold)]
}

def render-active [y0: int, x: int, w: int, rows: int, timer: any, tasks: list]: nothing -> record {
    assert ($y0 > 1) $"render-active: line ($y0) is the tab bar's"
    mut ops = [(put $y0 $x ACTIVE dim)]
    mut y = $y0 + 1

    if $timer == null and ($tasks | is-empty) { return {y: ($y + 2), ops: ($ops | append (put $y $x "  -" dim))} }
    if $timer != null {
        let label = $"timew: (tags-of $timer | str join ' ' | if $in == '' { '(untagged)' } else { $in })"
        $ops = $ops ++ (put-row $y $x $w $label (elapsed $timer.start?))
        $y += 2
    }

    for task in $tasks {
        if $y >= $rows - 3 { break }
        let meta = [$"#($task.id? | default 0)" $task.priority? (urgency $task) (due-relative $task)
            (if ($task.project? | is-empty) { null } else { $"@($task.project)" })]
            | where { is-not-empty } | append (tags-of $task | first $ACTIVE_TAG_LIMIT | each { $"+($in)" })

        $ops = $ops ++ (put-row $y $x $w (desc-of $task) (elapsed $task.start?))
        $ops = $ops | append (put ($y + 1) $x (truncate ($meta | str join "  ") $w) dim)
        $y += 3
    }

    let end = $y
    assert ($ops | all { $in.y < $end }) $"render-active: what follows on line ($end) is drawn over the active tasks"
    {y: $y, ops: $ops}
}

def render-next [y0: int, x: int, w: int, rows: int, tasks: list]: nothing -> list {
    if ($tasks | is-empty) { return [(put $y0 $x NEXT dim) (put ($y0 + 1) $x "  -" dim)] }
    let id_w = 5
    let due_w = 10
    assert ($w > $id_w + $due_w + 1) $"render-next: no room for a task in ($w) columns"

    let rows_drawn = $tasks | first ([($rows - 1 - $y0 - 1) 0] | math max) | enumerate | each {|row|
        let t = $row.item
        let y = $y0 + 1 + $row.index
        let due = due-relative $t

        [
            (put $y $x ($t.id? | default 0 | fill -a r -w 3) dim)
            (put $y ($x + $id_w) (truncate (desc-of $t) ($w - $id_w - $due_w - 1)) (priority-style $t))
            (put $y ($x + $w - $due_w) ($due | fill -a r -w $due_w) dim)
        ]
    } | flatten

    assert ($rows_drawn | all { $in.y < $rows - 1 }) $"render-next: a task is drawn over the footer on line ($rows - 1)"
    $rows_drawn | prepend (put $y0 $x NEXT dim)
}

def render-projects [y0: int, x: int, w: int, max_y: int, stats: list]: nothing -> record {
    assert ($y0 > 1) $"render-projects: line ($y0) is the tab bar's"
    assert ($max_y > $y0 + 1) $"render-projects: no line between ($y0) and ($max_y)"
    mut ops = [(put $y0 $x PROJECTS dim)]
    mut y = $y0 + 1

    if ($stats | is-empty) { return {y: ($y + 2), ops: ($ops | append (put $y $x "  -" dim))} }
    let pct_w = 4
    let name_w = [1 ($w - $BAR_PROJECT_W - $pct_w - 2)] | math max
    assert ($name_w + $BAR_PROJECT_W + 1 + $pct_w <= $w) $"render-projects: the percentages do not fit ($w) columns"

    for p in $stats {
        if $y >= $max_y - 1 { break }
        assert ($p.pending + $p.completed > 0) $"render-projects: ($p.name) has no task, project-stats drops those"

        let percent = $p.completed / ($p.pending + $p.completed) * 100 | math round | into int
        let filled = $BAR_PROJECT_W * $percent / 100 | math round | into int

        $ops = $ops ++ [
            (put $y $x (truncate $p.name ($name_w - 1)))
            (put $y ($x + $name_w) (bar $filled $BAR_PROJECT_W) dim)
            (put $y ($x + $name_w + $BAR_PROJECT_W + 1) $"($percent | fill -a r -w 2)%" dim)
        ]
        $y += 1

        for t in $p.top {
            if $y >= $max_y - 1 { break }
            let desc = truncate (desc-of $t) ([1 ($w - 7)] | math max)
            $ops = $ops | append (put $y $x $"  ($t.id? | default 0 | fill -a r -w 3) ($desc)" dim)
            $y += 1
        }
    }

    assert ($y < $max_y) $"render-projects: ends on line ($y), the times start at ($max_y)"
    {y: ($y + 1), ops: $ops}
}

def render-time [y0: int, x: int, w: int, rows: int, label: string, totals: list]: nothing -> record {
    let head = put $y0 $x $label dim
    if ($totals | is-empty) { return {y: ($y0 + 3), ops: [$head (put ($y0 + 1) $x "  -" dim)]} }

    let max_secs = $totals.0.secs
    let label_w = [1 ($w - $BAR_TIME_W - 7)] | math max
    assert equal $max_secs ($totals.secs | math max) "render-time: the totals are not sorted, a bar would be longer than its column"
    assert ($label_w + $BAR_TIME_W + 7 <= $w) $"render-time: the hours do not fit ($w) columns"
    let shown = $totals | first ([($rows - 1 - $y0 - 1) 0] | math max)
    let y = $y0 + 1 + ($shown | length)

    let ops = $shown | enumerate | each {|row|
        let ty = $y0 + 1 + $row.index
        let share = if $max_secs > 0 { $BAR_TIME_W * $row.item.secs / $max_secs | math round | into int } else { 1 }
        let filled = [1 $share] | math max

        [(put $ty $x (truncate $row.item.name ($label_w - 1)))
            (put $ty ($x + $label_w) (bar $filled $BAR_TIME_W) dim)
            (put $ty ($x + $label_w + $BAR_TIME_W + 1) (hours $row.item.secs) bold)]
    } | flatten

    assert ($ops | all { $in.y < $y }) $"render-time: the sum on line ($y) is drawn over an entry"
    {y: ($y + 2), ops: ([$head] ++ $ops ++ [(put $y ($x + $w - 6) (hours ($totals.secs | math sum)))])}
}

def render-dashboard [state: record, cols: int, rows: int]: nothing -> list {
    let col_x = $cols * $COLUMN_RATIO | into int
    let left_w = $col_x - $COLUMN_PAD
    let right_w = $cols - $col_x - $COLUMN_PAD - 1
    let rx = $col_x + $COLUMN_PAD
    let day = today
    assert ($cols >= $MIN_WIDTH) $"render-dashboard: ($cols) columns, frame draws from ($MIN_WIDTH)"
    assert ($rows >= $MIN_HEIGHT) $"render-dashboard: ($rows) lines, frame draws from ($MIN_HEIGHT)"
    assert ($rx > $col_x) $"render-dashboard: the right column starts at ($rx), on the divider at ($col_x)"
    assert ($rx + $right_w < $cols) $"render-dashboard: the right column ends at ($rx + $right_w) of ($cols)"

    let active = render-active 2 1 $left_w $rows $state.timer $state.active
    let projects = render-projects 2 $rx $right_w ($rows // 2 + 1) (project-stats $state.tasks)
    let todays = $state.week | where { $in.start? != null and (local-date $in.start) == $day }
    let today_time = render-time ($projects.y + 1) $rx $right_w $rows TODAY (time-totals $todays)
    let week_time = render-time ($today_time.y + 1) $rx $right_w $rows "THIS WEEK" (time-totals $state.week)
    let next = render-next ($active.y + 1) 1 $left_w $rows (next-up $state)
    let divider = 2..<($rows - 1) | each { put $in $col_x "|" dim }

    assert ($today_time.y > $projects.y) "render-dashboard: today's times are drawn over the projects"
    assert ($week_time.y > $today_time.y) "render-dashboard: the week's times are drawn over today's"
    (assert ($active.ops ++ $next | all { $in.x + ($in.s | str length -g) <= $col_x })
        $"render-dashboard: the left column crosses the divider at ($col_x)")

    $divider ++ $active.ops ++ $next ++ $projects.ops ++ $today_time.ops ++ $week_time.ops
}

def lines-task-table [tasks: list]: nothing -> list {
    if ($tasks | is-empty) { return [(line "  No tasks in this category." dim)] }
    let project_w = 15

    let row = {|id, pri, urg, project|
        $" ($id | fill -a r -w 3)  ($pri | fill -a r -w 3)  ($urg | fill -a r -w 4)  ($project | fill -w $project_w) "
    }

    [(line $"(do $row ID PRI URG PROJECT)DESCRIPTION" dim)] ++ ($tasks | each {|t|
        let tags = if (tags-of $t | is-empty) { "" } else { $" [(tags-of $t | str join ',')]" }
        let project = truncate ($t.project? | default "-" | if $in == "" { "-" } else { $in }) ($project_w - 1)
        let text = do $row ($t.id? | default 0) ($t.priority? | default "-") (urgency $t) $project
        line $"($text)(desc-of $t)($tags)" (priority-style $t)
    })
}

def lines-agent-items [items: list]: nothing -> list {
    assert ($items | all { "project" in $in }) "lines-agent-items: a ticket does not say whose it is, its id counts per project"
    or-none ($items | each {|i|
        [(line $"  ($i.project) #($i.id) ($i.desc)" bold) (line $"      -> ($i.link | default '(none annotated)')" dim)]
    } | flatten)
}

def lines-due [tasks: list, label: string, describe: closure]: nothing -> list {
    assert ($label | is-not-empty) "lines-due: a list without a heading"
    let rows = $tasks | each {|t|
        let when = do $describe $t | fill -a r -w 10
        line $"  #($t.id? | default 0 | fill -w 4) ($when)  (desc-of $t)" (priority-style $t)
    }

    [(line $label bold)] ++ (or-none $rows) ++ [(line "")]
}

# Own pending tasks with a tag containing one of the tab's words, and the agent tickets of its kind.
def human-items [state: record, tab: string]: nothing -> record {
    assert ($tab in $HUMAN_TABS) $"human-items: nothing on ($tab) waits on me"
    let spec = $HUMAN_TABS | get $tab
    let projects = $state.agents | where note == ""
    assert ($projects | all { $spec.kind in $in }) $"human-items: agent-db lists no ($spec.kind) tickets"
    let tagged = {|task| tags-of $task | any {|tag| $spec.words | any {|word| $tag | str lowercase | str contains $word } } }

    {
        spec: $spec
        tasks: ($state.tasks | where {|task| $task.status? == pending and (do $tagged $task) })
        agents: ($projects | each {|project| $project | get $spec.kind | insert project $project.name } | flatten)
    }
}

def tab-lines [state: record, tab: string]: nothing -> list {
    assert ($tab in $TABS) $"tab-lines: no tab ($tab), it would show the burndown"
    assert ($tab != $TABS.0) $"tab-lines: ($tab) is drawn by render-dashboard, it would show the burndown"
    match $tab {
        Review | Clarify => {
            let items = human-items $state $tab

            ([(line $items.spec.tasks bold)] ++ (lines-task-table $items.tasks)
                ++ [(line "") (line $items.spec.agents bold)] ++ (lines-agent-items $items.agents))
        }
        Due => ((lines-due (by-due-day $state.tasks {|due, day| $due < $day }) OVERDUE {|t| due-relative $t })
            ++ (lines-due (by-due-day $state.tasks {|due, day| $due == $day }) "DUE TODAY" {|t| due-relative $t })
            ++ (lines-due (aging $state.tasks) "AGING (oldest pending)" {|t| age $t }))
        GitHub => {
            let issues = github-issues $state.tasks

            [(line "GITHUB ISSUES (bugwarrior)" bold)] ++ (or-none (lines-github $issues ($issues | length)))
        }
        Agents => ([(line "AGENT FLOW (per project)" bold)] ++ (lines-agent-flow $state.agents))
        _ => ([(line "BURNDOWN (daily)" bold)] ++ (or-none ($state.burndown | lines | each { line $in })))
    }
}

def tab-count [state: record, tab: string]: nothing -> any {
    assert ($tab in $TABS) $"tab-count: no tab ($tab), it would show without a count"
    match $tab {
        Review | Clarify => { let items = human-items $state $tab; ($items.tasks | length) + ($items.agents | length) }
        Due => (by-due-day $state.tasks {|due, day| $due <= $day } | length)
        GitHub => (github-issues $state.tasks | length)
        Agents => ($state.agents | get --optional open | compact | append 0 | math sum)
        _ => null
    }
}

def paint [ops: list, cols: int, rows: int]: nothing -> nothing {
    assert ($ops | is-not-empty) "paint: the screen is cleared and stays empty"
    $ops | where { $in.y >= 0 and $in.y < $rows and $in.x >= 0 and $in.x < $cols - 1 }
    | each {|op|
        $"\e[($op.y + 1);($op.x + 1)H($STYLES | get $op.style)($op.s | str substring -g 0..<($cols - $op.x - 1))\e[0m"
    }
    | str join | $"\e[H\e[J($in)" | print --no-newline
}

def frame [state: record, tab: int, scroll: int, cols: int, rows: int]: nothing -> record {
    assert ($tab in 0..<($TABS | length)) $"frame: no tab ($tab) of ($TABS | length)"
    assert ($scroll >= 0) $"frame: scrolled to line ($scroll)"

    if $rows < $MIN_HEIGHT or $cols < $MIN_WIDTH {
        paint [(put 0 0 "terminal too small" bold)] $cols $rows
        return {scroll: $scroll}
    }

    let labels = $TABS | enumerate | each {|t|
        let bare = $" ($t.index + 1):($t.item)"
        let count = tab-count $state $t.item | if $in == null { " " } else { $" \(($in)\) " }
        {full: $"($bare)($count)", bare: $bare, style: (if $t.index == $tab { "reverse" } else { "dim" })}
    }

    # drop the counts and the per-tab gap when the full bar would overflow, so every tab fits a narrow tty
    let fits = ($labels.full | each { ($in | str length) + 1 } | math sum) + 1 <= $cols - 1

    let tab_bar = $labels | reduce --fold {x: 1, ops: []} {|l, acc|
        let text = if $fits { $l.full } else { $l.bare }
        {x: ($acc.x + ($text | str length) + 1), ops: ($acc.ops | append (put 0 $acc.x $text $l.style))}
    }
    if $fits { assert ($tab_bar.x <= $cols) $"frame: the tabs end at ($tab_bar.x) of ($cols), counts and gaps were to fit" }

    let body = if $tab == 0 { {ops: (render-dashboard $state $cols $rows), scroll: $scroll} } else {
        let all = tab-lines $state ($TABS | get $tab)
        let visible = $rows - 3
        let top = [0 ([$scroll (($all | length) - $visible)] | math min)] | math max
        let shown = $all | skip $top | first $visible | enumerate
        assert ($top <= $scroll) $"frame: scrolled on by itself, from ($scroll) to ($top)"
        assert ($shown | is-not-empty) $"frame: scrolled past the ($all | length) lines of ($TABS | get $tab)"
        {ops: ($shown | each { put (2 + $in.index) 1 $in.item.s $in.item.style }), scroll: $top}
    }

    let updated = $"  updated ($state.updated) "
    let keys = $" 1-($TABS | length) ($FOOTER_KEYS)"
    let room = $cols - 1 - ($keys | str length)
    let footer = $keys + (if $room >= ($updated | str length) { $updated | fill -a r -w $room } else { "" })

    let footer_w = [($cols - 1) ($keys | str length)] | math max
    assert (($footer | str length) <= $footer_w) $"frame: the update time ends past the last column, ($cols)"

    let body_ops = $body.ops | where y < $rows - 1
    assert ($body_ops | all { $in.y > 1 }) $"frame: ($TABS | get $tab) is drawn over the tab bar"
    assert equal ($tab_bar.ops | where style == reverse | length) 1 "frame: the tab bar does not show which tab is open"
    let rule = put 1 0 ("" | fill -c "-" -w ($cols - 1)) dim
    paint ($tab_bar.ops ++ [$rule] ++ $body_ops ++ [(put ($rows - 1) 0 $footer dim)]) $cols $rows

    {scroll: $body.scroll}
}

def tui []: nothing -> nothing {
    assert (is-terminal --stdout) "tui: no terminal to draw on, main prints the page there"
    let never = 0 | into datetime

    mut state: record = {
        tasks: [], week: [], burndown: "", agents: [], active: [], timer: null
        slow_at: $never, fast_at: $never, updated: ""
    }

    mut tab = 0
    mut scroll = 0

    loop {
        if (date now) - $state.slow_at >= $SLOW_REFRESH {
            let rows = (term size).rows
            print --no-newline $"\e[($rows);1H\e[2K($STYLES.dim) refreshing...\e[0m"
            $state = refresh-slow $state
        }

        if (date now) - $state.fast_at >= $FAST_REFRESH { $state = refresh-fast $state }

        let size = term size
        $scroll = (frame $state $tab $scroll $size.columns $size.rows).scroll
        let event = try { input listen --types [key resize] --timeout $REDRAW_INTERVAL } catch { null }

        if $event == null or $event.type? != key { continue }
        let key = if $event.key_type == char { $event.code } else { $event.code | str lowercase }
        if $key in [q Q esc] or ($key == c and control in $event.modifiers) { break }

        match $key {
            r => { $state = $state | merge {slow_at: $never, fast_at: $never} }
            $d if $d =~ '^[1-9]$' and ($d | into int) <= ($TABS | length) => { $tab = ($d | into int) - 1; $scroll = 0 }
            tab | right | l => { $tab = ($tab + 1) mod ($TABS | length); $scroll = 0 }
            backtab | left | h => { $tab = ($tab + ($TABS | length) - 1) mod ($TABS | length); $scroll = 0 }
            down | j => { $scroll += 1 }
            up | k => { $scroll = [0 ($scroll - 1)] | math max }
            _ => {}
        }

        assert ($tab in 0..<($TABS | length)) $"tui: ($key) leads to tab ($tab) of ($TABS | length)"
    }
}

# Read-only dashboard of tasks, time, issues and agent task dbs: a TUI on a tty, else one printed page.
def main [
    --print # print one page instead of the TUI (default off a tty)
    --page (-p) # print one page through less
]: nothing -> nothing {
    constants-check
    $env.TASKRC = xdg config ...$HUMAN_TASKRC
    hide-env --ignore-errors TASKDATA TIMEWARRIORDB
    # an agent's shell points these at its project's own db
    assert ("TASKDATA" not-in $env) $"task-dashboard: TASKDATA beats my taskrc: ($env.TASKDATA?)"
    assert ("TIMEWARRIORDB" not-in $env) $"task-dashboard: the times would come from ($env.TIMEWARRIORDB?)"
    let tty = (is-terminal --stdout)

    if $print or $page or not $tty {
        let text = page
        if $page and $tty and (command-exists less) { $"($text)\n" | ^less -R } else { print $text }
        return
    }

    print --no-newline $SCREEN_ENTER
    try { tui } finally { print --no-newline $SCREEN_LEAVE }
}
