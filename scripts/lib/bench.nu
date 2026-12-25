# dot test bench: warm runs against felt budgets; each dot it starts skips the system and leaves no run log behind.

use std/assert
use state.nu [xdg tmp-dir-run]
use log.nu [runs-dir RUNS_KEEP]
use cli.nu [build]
use ../../configs/desktop/quickshell/test/qml-test.nu [session-run shell-offscreen-build]
use ../../configs/desktop/quickshell/test/toggles-world.nu

const DOT = path self ../dot.nu
const TOGGLES_DIR = path self ../toggles
const TOGGLE_STATUS = path self ../toggles/status.nu
const METRICS = path self ../../configs/core/alloy/scripts/desktop-metrics.nu
const SHELL_TREE = path self ../../configs/desktop/quickshell/config
# what quickshell logs once the whole config is made; a test shell that has not got there by the wait is stuck
const SHELL_LOADED = "Configuration Loaded"
const SHELL_WAIT_MAX = 30sec
const WALLPAPER_SCRIPT = path self ../../configs/core/wallust/scripts/wallpaper.nu
const THEMES_DIR = path self ../../themes
const WALLPAPERS_DIR = path self ../../wallpapers
# a theme with its wallpaper in the repo, so the render reads the same files on every machine
const THEME_BENCH = "kanagawa"
# the calculator as AppSearch.qml's calcDebounce runs it per query: a verbose run for warnings, then the terse answer
const QALC_SCRIPT = [
    "command -v qalc >/dev/null 2>&1 || exit 127"
    "timeout 5 qalc -s 'upxrates 0' -s 'assumptions real' \" $1\" </dev/null | grep -E '^(warning|error): ' | grep -v 'exchange rates' >&2"
    "exec timeout 5 qalc -t -s 'unicode off' \" $1\" </dev/null"
] | str join "; "
# a unit conversion, so qalc loads its unit definitions as a typical query does
const QALC_QUERY = "5 km/h to m/s"
const RESULTS_PARTS = [dotfiles bench]
# how log.nu names a run's files
const RUN_ID = '^\d{8}T\d{6}-[a-z0-9]+$'
const RUNS_DEFAULT = 20
# commands of a second and more: fewer runs keep the suite to a few minutes
const RUNS_SLOW = 10
const RUNS_LINT = 3
const WARMUP_RUNS = 2
const PERCENTILE_TAIL = 0.95
const GROUP_DEFAULT = "default"
const GROUP_SLOW = "slow"
# a cheap module for the no-op apply of one: two config files, no hook
const MODULE_CHEAP = "core/btop"
# what a person types into the settings window: first keystrokes, words, and the newcomer's words the synonyms catch
const SEARCH_QUERIES = [
    b th wi bluetooth font theme dark wifi vpn keyboard "caps lock" "screen timeout" wallpaper "monitor scale"
    "night light" printer docker dpi idle browser proxy git
]
# dot status and dot status --json exit 1 when a check fails; apply exits 3 with work pending
const EXITS_STATUS = [0 1]
const EXITS_APPLY = [0 3]
const EXITS_OK = [0]
# a median this much slower than the bench's last run is called out under the table
const DELTA_NOTABLE = 0.10
const COLUMNS = [
    [key width];
    [bench 26] [budget 7] [best 9] [median 9] [p95 9] [max 9] [spread 9] [runs 5] [verdict 8] [median_delta 13]
    [p95_delta 10]
]

def ms-from [duration: duration]: nothing -> float {
    assert ($duration >= 0sec) $"ms-from: ($duration), the clock was set back during a sample"
    ($duration | into int) / 1_000_000
}

def ms-text [ms: float]: nothing -> string { $ms | math round --precision 1 | into string }

# Removes the run log a dot started under DOT_RUN_POINTER and its side files, so benches never prune a real run's.
def run-forget [pointer: path]: nothing -> nothing {
    assert ($pointer | path exists) $"run-forget: no pointer ($pointer), a run log would stay behind"
    let run = open --raw $pointer | str trim
    if $run == "" { return }
    let id = $run | path parse | get stem
    # the glob below removes: an empty id would take every dot file beside it
    assert ($id =~ $RUN_ID) $"run-forget: ($run) is no run log"
    glob ($run | path dirname | path join $"($id).*") | each { rm --force $in } | ignore
}

# argv once under the bench environment: its reply and its wall time.
def process-run [argv: list<string>, scratch: path]: nothing -> record {
    assert ($argv | is-not-empty) "process-run: nothing to run, every bench would time an empty call"
    assert ($scratch | path exists) $"process-run: no scratch dir ($scratch)"
    let pointer = mktemp --tmpdir-path $scratch
    let start = date now
    let reply = with-env {DOT_SYSTEM: skip, DOT_RUN_POINTER: $pointer} { run-external ...$argv | complete }
    let ms = ms-from ((date now) - $start)

    run-forget $pointer
    rm --force $pointer

    $reply | insert ms $ms
}

# One timed run of argv; an exit outside ok fails the bench with the command's own last lines.
def process-time-ms [argv: list<string>, ok: list<int>, scratch: path]: nothing -> float {
    assert ($ok | is-not-empty) $"process-time-ms: no exit code passes for ($argv | str join ' ')"
    let reply = process-run $argv $scratch

    if $reply.exit_code not-in $ok {
        let tail = $reply.stderr + $reply.stdout | lines | last 5 | str join "\n"
        error make {msg: $"`($argv | str join ' ')` exited ($reply.exit_code), want one of ($ok | str join ' ')\n($tail)"}
    }

    $reply.ms
}

# What the settings window loads, captured once: the search bench times only the typing, never the load.
def settings-data-js [scratch: path]: nothing -> string {
    let capture = {|argv: list<string>|
        let reply = process-run $argv $scratch
        if ($reply.stdout | str trim | is-empty) { error make {msg: $"`($argv | str join ' ')` printed nothing: ($reply.stderr | str trim)"} }
        $reply.stdout | from json | to json --raw
    }

    assert ($TOGGLE_STATUS | path exists) $"settings-data-js: no ($TOGGLE_STATUS)"
    [
        ".pragma library"
        $"var options = (do $capture [$DOT set --json])"
        $"var toggles = (do $capture [$TOGGLE_STATUS --options])"
        $"var status = (do $capture [$DOT status --json])"
    ] | str join "\n"
}

# The settings window as a person types into it, in a test shell offscreen: the loaded data set straight in, then each
# query a key at a time through its key handler, every key timed up to its rows laid out (a search waiting on a pause
# in typing runs at once); QML's Date.now() has whole milliseconds only.
const SETTINGS_DRIVER = '
import QtQuick
import Quickshell
import "plugins/settings"
import "settings-data.js" as Data

ShellRoot {
  Settings {
    id: settings
    standalone: true
  }

  Timer {
    running: true
    interval: 0
    onTriggered: {
      settings.machineStore = String(Data.options.machine_store || "none")
      settings.moduleData = Data.options.modules
      settings.machineData = Data.options.platform || null
      settings.toggles = Data.toggles
      settings.dotStatus = Data.status
      settings.loaded = true
      settings.opened = true
      var queries = @QUERIES@
      for (var pass = 0; pass < @PASSES@; pass++) {
        for (var q = 0; q < queries.length; q++) {
          for (var i = 0; i < queries[q].length; i++) {
            var start = Date.now()
            settings.handleKey(0, queries[q][i], 0, false)
            if (settings.searchNow) settings.searchNow()
            if (pass >= @WARMUP@) console.log("SAMPLE " + (Date.now() - start) + " " + settings.rows.length + " " + queries[q].slice(0, i + 1))
          }
          settings.handleKey(Qt.Key_Escape, "", 0, false)
          if (settings.searchNow) settings.searchNow()
        }
      }
      console.log("BENCH DONE")
      Qt.quit()
    }
  }
}
'
# a pass types every query: a few hundred keys, so the window bench runs fewer passes than a bench runs commands
const SETTINGS_PASS_DIVISOR = 4
const SETTINGS_WAIT_MAX = 10min

def search-samples [runs: int, warmup: int, scratch: path]: nothing -> list<float> {
    let root = $scratch | path join settings-window
    let shell = $root | path join shell
    mkdir $root
    shell-offscreen-build $SHELL_TREE $shell
    settings-data-js $scratch | save --force ($shell | path join settings-data.js)
    assert ($runs > 0) $"search-samples: ($runs) runs"
    let warmup = [1 ($warmup // $SETTINGS_PASS_DIVISOR)] | math max
    let passes = $warmup + ([1 ($runs // $SETTINGS_PASS_DIVISOR)] | math max)
    assert ($passes > $warmup) $"search-samples: all ($passes) passes are warmup, none is timed"
    let driver = $SETTINGS_DRIVER | str replace "@QUERIES@" ($SEARCH_QUERIES | to json --raw)
        | str replace "@PASSES@" ($passes | into string) | str replace "@WARMUP@" ($warmup | into string)
    assert ($driver !~ '@[A-Z]+@') "search-samples: a placeholder of the driver is left"
    $driver | save --force ($shell | path join settings-bench.qml)

    let run = session-run $root $SETTINGS_WAIT_MAX [quickshell --no-color -p ($shell | path join settings-bench.qml)]
    let log = $run.stdout + $run.stderr
    if not ($log | str contains "BENCH DONE") {
        error make {msg: $"the settings window bench never finished, exit ($run.exit_code)\n($log | lines | last 15 | str join "\n")"}
    }

    let samples = $log | lines | parse --regex 'SAMPLE (?<ms>\d+) ' | get ms | into float
    let keys = $SEARCH_QUERIES | each { str length } | math sum
    assert (($samples | length) >= $keys * ($passes - $warmup)) (
        $"search-samples: ($samples | length) samples of ($keys) keys a pass, some went untimed"
    )
    $samples
}

# Warmup runs, then the timed ones: step takes the run's index, so a bench can take states in turn, and returns its ms.
def samples-take [runs: int, warmup: int, step: closure]: nothing -> list<float> {
    assert ($runs > 0) $"samples-take: ($runs) runs leave nothing to sum up"
    assert ($warmup >= 0) $"samples-take: ($warmup) warmup runs"
    let samples = 0..<($warmup + $runs) | each {|index| do $step $index } | skip $warmup
    assert equal ($samples | length) $runs "samples-take: a step returned no time"
    $samples
}

# A bench timing argv; prepare, when given, builds argv once in the bench's scratch dir (a scratch config, a world).
def process-bench [
    name: string
    budget_ms: int
    argv: list<string>
    ok: list<int>
    runs: int
    group: string = $GROUP_DEFAULT
    --prepare: closure
]: nothing -> record {
    assert ($budget_ms > 0) $"process-bench ($name): a budget of ($budget_ms) ms is always missed"
    assert (($argv | is-empty) == ($prepare != null)) $"process-bench ($name): argv comes from the list or from prepare, never both"
    {
        name: $name, group: $group, budget_ms: $budget_ms, runs: $runs
        measure: {|runs, warmup, scratch|
            let argv = if $prepare == null { $argv } else { do $prepare $scratch }
            samples-take $runs $warmup {|_| process-time-ms $argv $ok $scratch }
        }
    }
}

# The live tree as an offscreen test shell that quits on the first event loop pass.
def shell-offscreen-quitting [shell: path]: nothing -> nothing {
    shell-offscreen-build $SHELL_TREE $shell

    let root = $shell | path join shell.qml
    let source = open --raw $root
    if not ($source | str contains "ShellRoot {\n") { error make {msg: $"($root): no `ShellRoot {` line to add the quit to"} }
    $source | str replace "ShellRoot {\n" "ShellRoot {\n  Timer { running: true; interval: 0; onTriggered: Qt.quit() }\n" | save --force $root
}

# One test shell from its start to the loaded line, in desktop.test.nu's sandbox: offscreen, offline, a private bus and
# home, so neither my session nor my bar sees it.
def shell-start-ms [root: path, shell: path]: nothing -> float {
    assert ($shell | path exists) $"shell-start-ms: no test shell in ($shell)"
    let start = date now
    let run = session-run $root $SHELL_WAIT_MAX [quickshell --no-color --log-times -p $shell]
    let log = $run.stdout + $run.stderr
    let loaded = $log | lines | parse --regex $"^\(?<time>\\S+ \\S+\)\\s+INFO: ($SHELL_LOADED)" | get --optional 0.time

    if $loaded == null {
        error make {msg: $"test shell never logged ($SHELL_LOADED), exit ($run.exit_code)\n($log | lines | last 15 | str join "\n")"}
    }

    ms-from (($loaded | into datetime --format "%Y-%m-%d %H:%M:%S%.3f" --timezone local) - $start)
}

# wallust's live config with every template target moved into scratch, as the XDG dirs a theme render runs under, so
# it writes nothing a live program reads.
def theme-scratch-env [scratch: path]: nothing -> list<string> {
    let config = $scratch | path join theme config
    let cache = $scratch | path join theme cache
    assert ($cache != (xdg cache)) "theme-scratch-env: the render would write what live programs read"
    mkdir $config $cache
    ^cp --recursive (xdg config wallust) $config

    let toml = $config | path join wallust wallust.toml
    open --raw $toml | str replace --all (xdg cache) $cache | save --force $toml
    let targets = open $toml | get templates | values | get target
    assert ($targets | is-not-empty) $"theme-scratch-env: ($toml) renders no template, nothing to time"
    let live = $targets | where not ($it starts-with $cache)
    if ($live | is-not-empty) { error make {msg: $"($toml): targets outside the scratch cache: ($live | str join ' ')"} }

    [$"XDG_CONFIG_HOME=($config)" $"XDG_CACHE_HOME=($cache)"]
}

def theme-wallpaper []: nothing -> path {
    let wallpaper = $WALLPAPERS_DIR | path join (open ($THEMES_DIR | path join $"($THEME_BENCH).json")).wallpaper
    assert ($wallpaper | path exists) $"theme-wallpaper: ($THEME_BENCH) names no wallpaper of the repo: ($wallpaper)"
    $wallpaper
}

# A toggle's set path in toggles-world's sandbox, its states taken in turn: every system command there is a stub over
# a fake world, so nothing on the machine flips. The bwrap start is in each sample, the live click has none.
def toggle-set-bench [name: string, budget_ms: int, toggle: string, states: list<string>]: nothing -> record {
    assert (($states | uniq | length) > 1) $"toggle-set-bench ($name): setting ($states | str join ' ') again and again flips nothing"
    assert ($TOGGLES_DIR | path join $"toggle-($toggle).nu" | path exists) $"toggle-set-bench ($name): no toggle ($toggle)"
    {
        name: $name, group: $GROUP_DEFAULT, budget_ms: $budget_ms, runs: $RUNS_DEFAULT
        measure: {|runs, warmup, scratch|
            let world = $scratch | path join $name
            mkdir $world
            toggles-world world-init $world

            samples-take $runs $warmup {|index|
                let state = $states | get ($index mod ($states | length))
                let start = date now
                let reply = toggles-world toggle $world $toggle $state
                let ms = ms-from ((date now) - $start)
                if $reply.exit_code != 0 { error make {msg: $"toggle-($toggle) ($state) exited ($reply.exit_code)\n($reply.stderr)"} }
                $ms
            }
        }
    }
}

# The suite. Every budget is what a person waiting on it feels, never what the code does today.
def benches []: nothing -> list<record> {
    # a toggle's state on the bar, in the menu and in settings: past 200 ms a click shows the old state
    let toggles = glob ($TOGGLES_DIR | path join toggle-*.nu) | sort | each {|script|
        process-bench ($script | path parse | get stem) 200 [$script get --json] $EXITS_OK $RUNS_DEFAULT
    }

    assert ($toggles | is-not-empty) $"benches: no toggle in ($TOGGLES_DIR)"
    assert ($WALLPAPER_SCRIPT | path exists) $"benches: no ($WALLPAPER_SCRIPT), the derived theme bench would time its failure"
    assert ($METRICS | path exists) $"benches: no ($METRICS)"

    [
        # the no-op user layer, 5 s; first, so its warmup records new inputs and plan below times the steady state
        (process-bench apply-user 5000 [$DOT apply --user] $EXITS_APPLY $RUNS_SLOW)
        # one module after an edit, the inner loop of changing a config: past 2 s the loop drags
        (process-bench apply-one 2000 [$DOT apply $MODULE_CHEAP] $EXITS_APPLY $RUNS_SLOW)
        # a terminal command run before every apply to see what it would do: a few seconds before it reads as stuck
        (process-bench plan 3000 [$DOT plan] $EXITS_OK $RUNS_SLOW)
        # read in a terminal: two seconds before it feels slow for a report
        (process-bench status 2000 [$DOT status] $EXITS_STATUS $RUNS_SLOW)
        # the bar's and failure-notify's health check, on a timer: under a second so it never piles up
        (process-bench status-brief 1000 [$DOT status --brief] $EXITS_STATUS $RUNS_DEFAULT)
        # the settings window's System section and desktop-metrics read it: a second, then the section looks empty
        (process-bench status-json 1000 [$DOT status --json] $EXITS_STATUS $RUNS_DEFAULT)
        # what the settings window loads on open: past 750 ms the window sits empty long enough to notice
        (process-bench set-json 750 [$DOT set --json] $EXITS_OK $RUNS_DEFAULT)
        # the settings window's quick toggles, loaded beside dot set --json on open: the same 750 ms
        (process-bench toggles-status-options 750 [$TOGGLE_STATUS --options] $EXITS_OK $RUNS_DEFAULT)
        # every toggle at once, as the menu opens: 300 ms, a toggle's 200 plus room for the fan-out
        (process-bench toggles-status 300 [$TOGGLE_STATUS] $EXITS_OK $RUNS_DEFAULT)
        # the timer's user half every 5 minutes at Nice=10: three seconds keeps it a blip, its dot status --json included
        # when its cached checks are stale (desktop-metrics.nu CHECKS_REFRESH); warm runs time the cached path
        (process-bench desktop-metrics-user 3000 [$METRICS user] $EXITS_OK $RUNS_SLOW)
        # one keystroke in the settings search: past 100 ms typing lags behind the list
        {
            name: settings-search, group: $GROUP_DEFAULT, budget_ms: 100, runs: $RUNS_DEFAULT
            measure: {|runs, warmup, scratch| search-samples $runs $warmup $scratch }
        }
        # the shell after a login or SUPER+SHIFT+r, offscreen with stub panels: past a second without a bar it reads as broken
        {
            name: shell-start, group: $GROUP_DEFAULT, budget_ms: 1000, runs: $RUNS_SLOW
            measure: {|runs, warmup, scratch|
                let root = $scratch | path join shell-start
                let shell = $root | path join shell
                mkdir $root
                shell-offscreen-quitting $shell
                samples-take $runs $warmup {|_| shell-start-ms $root $shell }
            }
        }
        # the launcher's = answer lands 150 ms of debounce after the last key plus this: past 250 ms it trails the typing
        (process-bench qalc 250 [sh -c $QALC_SCRIPT qalc $QALC_QUERY] $EXITS_OK $RUNS_DEFAULT)
        # a theme picked: wallust renders every template before the desktop recolors; past 500 ms the pick feels ignored
        (process-bench theme-render 500 [] $EXITS_OK $RUNS_SLOW --prepare {|scratch|
            [env ...(theme-scratch-env $scratch) wallust cs -s -q --wallpaper (theme-wallpaper) ($THEMES_DIR | path join $"($THEME_BENCH).json")]
        })
        # a wallpaper picked: its palette derived, conditioned by palette.nu and rendered; 1.5 s, the recolor still follows
        (process-bench theme-render-derived 1500 [] $EXITS_OK $RUNS_SLOW --prepare {|scratch|
            let apply = $"use '($WALLPAPER_SCRIPT)' [derived-apply]; derived-apply '(theme-wallpaper)'"
            [env ...(theme-scratch-env $scratch) nu --no-config-file -c $apply]
        })
        # a click on a radio switch: past 500 ms it reads as missed and gets clicked again
        (toggle-set-bench toggle-set-wifi 500 wifi [off on])
        # focus mode flips dnd, keep-awake, night light and grading at once: a second before the click feels stuck
        (toggle-set-bench toggle-set-focus 1000 focus [on off])
        # the gate before every report (AGENTS.md: about a minute); 90 s before an agent's loop stalls
        (process-bench lint 90000 [$DOT test lint] $EXITS_OK $RUNS_LINT $GROUP_SLOW)
    ] ++ $toggles
}

# Nearest rank: the smallest sample at or above the fraction of all.
export def percentile [fraction: float]: list<float> -> float {
    let sorted = $in | sort
    assert ($sorted | is-not-empty) "percentile: of no sample"
    assert ($fraction > 0) $"percentile: ($fraction) is a fraction of all, above 0"
    assert ($fraction <= 1) $"percentile: ($fraction) is a fraction of all, 1 at most"
    let rank = [($fraction * ($sorted | length) | math ceil) 1] | math max
    $sorted | get ($rank - 1)
}

export def samples-summary [budget_ms: int]: list<float> -> record {
    assert ($budget_ms > 0) $"samples-summary: a budget of ($budget_ms) ms"
    let samples = $in
    assert ($samples | is-not-empty) "samples-summary: no sample to sum up"
    let p95 = $samples | percentile $PERCENTILE_TAIL
    assert ($p95 in $samples) $"samples-summary: a p95 of ($p95) ms that was never measured"
    assert ($samples | all { $in >= 0 }) "samples-summary: a run that ended before it began"

    {
        runs: ($samples | length)
        budget_ms: $budget_ms
        best_ms: ($samples | math min)
        median_ms: ($samples | math median)
        p95_ms: $p95
        max_ms: ($samples | math max)
        stdev_ms: ($samples | math stddev)
        within: ($p95 <= $budget_ms)
    }
}

# Each bench's median and p95 against its newest earlier run, as fractions; null where it never ran before.
export def results-delta [earlier: list<record>]: list<record> -> list<record> {
    let results = $in
    assert ($results | all { $in.median_ms >= 0 and $in.p95_ms >= 0 }) $"results-delta: a bench that ended before it began: ($results | to nuon)"
    $results | each {|now|
        let before = $earlier | where name == $now.name | get --optional 0

        if $before == null or $before.median_ms == 0 or $before.p95_ms == 0 {
            {name: $now.name, median: null, p95: null}
        } else {
            {name: $now.name, median: ($now.median_ms / $before.median_ms - 1), p95: ($now.p95_ms / $before.p95_ms - 1)}
        }
    }
}

def percent [fraction: any]: nothing -> string {
    if $fraction == null { return "" }
    let shown = $fraction * 100 | math round --precision 1
    assert ($shown >= -100) $"percent: ($shown)% is less than no time at all"
    $"(if $shown >= 0 { '+' } else { '' })($shown)%"
}

def results-dir []: nothing -> path { xdg state ...$RESULTS_PARTS }

# Every earlier run's results, newest first.
def results-earlier []: nothing -> list<record> {
    glob (results-dir | path join "*.json") | sort --reverse | each {|f| try { open $f | get results } catch { [] } } | flatten
}

# Fixed-width columns: nushell's table cuts columns at the terminal's width, or at 80 with none.
def results-print [results: list<record>, deltas: list<record>]: nothing -> nothing {
    assert equal $deltas.name $results.name "results-print: a bench without its delta, or one of another bench"
    let line = {|row| $COLUMNS | each {|c| $row | get $c.key | into string | fill --width $c.width } | str join "" | str trim --right }
    print (do $line ($COLUMNS | reduce --fold {} {|c, acc| $acc | insert $c.key ($c.key | str replace "_" " ") }))

    $results | each {|r|
        let delta = $deltas | where name == $r.name | get 0

        print (do $line {
            bench: $r.name
            budget: $r.budget_ms
            best: (ms-text $r.best_ms)
            median: (ms-text $r.median_ms)
            p95: (ms-text $r.p95_ms)
            max: (ms-text $r.max_ms)
            spread: $"+-(ms-text $r.stdev_ms)"
            runs: $r.runs
            verdict: (if $r.within { "ok" } else { "MISS" })
            median_delta: (percent $delta.median)
            p95_delta: (percent $delta.p95)
        })
    } | ignore

    print "times in ms; spread: standard deviation; delta: against the newest earlier run of the bench"
}

# The runs dir as it was, so a log a bench's dot pruned comes back; the logs the benches wrote are gone already.
def runs-restore [snapshot: path]: nothing -> nothing {
    assert ($snapshot | path exists) $"runs-restore: no snapshot ($snapshot), the pruned logs are lost"
    glob ($snapshot | path join "*") | each {|f|
        let dest = runs-dir | path join ($f | path basename)
        if not ($dest | path exists) { cp $f $dest }
    } | ignore
    let logs = glob ($snapshot | path join "*") | path basename
    assert ($logs | all {|f| runs-dir | path join $f | path exists }) "runs-restore: a run log is still missing"
}

# Runs the group's benches (or those whose name starts with only), prints and saves results; true when every p95 fits.
export def bench-run [only: any, runs: any, slow: bool]: nothing -> bool {
    assert ($runs == null or $runs > 0) $"bench-run: ($runs) timed runs, dot-cli refuses those"
    # its applies land in this home's files and links: from a second checkout (a worktree) they relink the machine to it
    let linked = $nu.home-dir | path join .local bin dot | path expand

    if $linked != ($DOT | path expand) {
        error make {msg: $"dot bench applies to this home, so it runs only from the linked checkout ($linked), not ($DOT | path expand)"}
    }

    let group = if $slow { $GROUP_SLOW } else { $GROUP_DEFAULT }
    let chosen = benches | where {|b| if $only != null { $b.name | str starts-with $only } else { $b.group == $group } }

    assert equal ($chosen.name? | default [] | uniq | length) ($chosen | length) $"bench-run: two benches of one name: ($chosen.name | str join ' ')"
    if ($chosen | is-empty) { error make {msg: $"no bench named ($only)*; one of: (benches | get name | str join ' ')"} }
    let outcome = tmp-dir-run {|scratch|
        let snapshot = $scratch | path join runs

        mkdir $snapshot
        glob (runs-dir | path join "*") | each { cp $in $snapshot } | ignore

        let outcome = try {
            let results = $chosen | each {|b|
                let count = $runs | default $b.runs
                print --stderr $"dot bench: ($b.name), ($count) runs"
                let samples = do $b.measure $count $WARMUP_RUNS $scratch
                {name: $b.name} | merge ($samples | samples-summary $b.budget_ms)
            }

            {ok: true, results: $results}
        } catch {|e| {ok: false, error: $e} }

        runs-restore $snapshot
        $outcome
    }

    if not $outcome.ok { error make $outcome.error }
    let deltas = $outcome.results | results-delta (results-earlier)
    results-print $outcome.results $deltas

    $deltas | where {|d| $d.median != null and $d.median > $DELTA_NOTABLE } | each {|d|
        print $"dot bench: ($d.name) median (percent $d.median) against its last run"
    } | ignore

    let now = date now
    mkdir (results-dir)
    let file = results-dir | path join $"($now | format date '%Y%m%dT%H%M%S').json"

    {
        time: ($now | format date '%+')
        build: (build)
        load: (open /proc/loadavg | split row " " | first 3 | into float)
        cpus: (^nproc | into int)
        results: $outcome.results
    } | to json | save --force $file

    print $"dot bench: saved ($file)"
    # as many as the run logs keep; the deltas read only each bench's newest earlier result
    glob (results-dir | path join "*.json") | sort | drop $RUNS_KEEP | each { rm $in } | ignore
    let missed = $outcome.results | where not within
    $missed | each { print $"dot bench: ($in.name) p95 (ms-text $in.p95_ms) ms over its ($in.budget_ms) ms budget" } | ignore

    $missed | is-empty
}
