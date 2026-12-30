#!/usr/bin/nu --no-config-file
# Names and labels are a contract with the homelab's alert rules (l-project-agents): a rename is told to homelab first.

use std/assert

const DIR = "/var/lib/node-textfile"
const SYSTEM_RUNS = "/var/lib/dotfiles/runs"
const RUNTIME_ROOT = "/run/user"
const USER_FILE = "desktop-metrics.json"
# a dev build (checkout under ~/projects, scratch copy in /tmp) dies on its own asserts: no desktop health, never pages
const DEV_EXE = '^(/tmp/|/var/tmp/|/home/[^/]+/projects/)'
# an agent's process or a fence job (systemd-run's run-p<pid> scope) crashing is work, not desktop health: never pages
const AGENT_CGROUP = 'app-com\.anthropic\.Claude|/run-p[0-9]+-i[0-9]+\.scope$'
const AGENT_CMDLINE = '/\.claude/shell-snapshots/|/tmp/claude-[0-9]+/'
const AGENT_CWD = '^/tmp/claude-[0-9]+/|/\.claude/worktrees/'
# a shell that dies in a project's tree is a test script signalling itself: its exe is only the interpreter
const SHELL_EXE = '/(bash|dash|sh|zsh)$'
export const COREDUMP_MESSAGE = "MESSAGE_ID=fc2e22bc6ee647b6b90729ab34a250b1"
# only what crashes-own reads: whole entries carry the stack trace and environment, 84 MB for a month of dumps
export const COREDUMP_FIELDS = "--output-fields=COREDUMP_EXE,COREDUMP_CMDLINE,COREDUMP_CGROUP,COREDUMP_CWD"
const HELP = {
    dot_run_last_timestamp_seconds: "Unix time the newest dot run of this verb ended"
    dot_run_last_success_timestamp_seconds: "Unix time the newest ok dot run of this verb ended"
    dot_run_last_ok: "1 when the newest dot run of this verb ended ok"
    dot_run_failures: "ERROR records in the newest dot apply or sync"
    dot_check_failed: "dot status checks of this kind at FAIL, pending work left out"
    dot_check_pending: "dot status checks of this kind with work pending (todo: an apply, a package install, a reboot)"
    desktop_failed_units: "Failed units of this systemd manager"
    apparmor_denials_total: "AppArmor denials since boot, by profile"
    desktop_crash_last_timestamp_seconds: "Unix time of the newest core dump of this program in 30 days"
    worker_up: "1 when offload's worker is installed on this desktop"
    jobs_running: "offload jobs running now, every worker user's together"
    job_last_exit: "Exit code of the newest finished offload job of this kind"
    job_last_seconds: "Run time in seconds of the newest finished offload job of this kind"
    job_last_peak_mib: "Peak memory in MiB of the newest finished offload job of this kind"
}
const USER_METRICS = [
    dot_run_last_timestamp_seconds dot_run_last_success_timestamp_seconds dot_run_last_ok dot_run_failures
    dot_check_failed dot_check_pending desktop_failed_units
]
const USER_LABELS = [verb check manager]
# a login's file is a few kilobytes
const USER_FILE_MAX = 1_000_000
# a run log per dot command; the newest are enough for each verb's last outcome
const RUNS_READ = 60
# dot status's checks take a second and up to a gigabyte: their rows are kept in the runtime dir and recounted once
# this old or once a dot run ended since, the 5-minute rest is a few milliseconds
const CHECKS_FILE = "desktop-metrics-checks.json"
const CHECKS_REFRESH = 30min
const VERBS_CHANGING = [apply sync set]
const CRASH_WINDOW = "-30d"
# programming/offload's worker: its entry, and each worker user's state file, named by its uid
const OFFLOAD_RUN = "/run/offload"
const OFFLOAD_METRICS = "/run/offload/metrics"
const OFFLOAD_WORKER = "/usr/local/lib/offload/worker.nu"
const OFFLOAD_KINDS = [static-site oci-image arch-base arch-packages run]
const OFFLOAD_FILE_MAX = 100_000
# another account's file is read as that uid with no group of its own
const NOBODY_GID = 65534
const READ_TIMEOUT = "5s"

def label-value [value: any]: nothing -> string {
    let escaped = $value | into string | str replace --all '\' '\\' | str replace --all '"' '\"' | str replace --all "\n" '\n'
    assert not ($escaped | str contains "\n") "label-value: a line break would end the sample inside its label"
    $escaped
}

# rows {name, type, labels: record, value} as exposition text, HELP and TYPE once per name
def exposition []: list<record> -> string {
    let given = $in
    let text = $given | group-by name | items {|name, rows|
        assert equal ($rows.type | uniq | length) 1 $"exposition: ($name) has several types"
        assert ($rows | all {|row| $row.labels | columns | all { $in =~ '^[a-z_]+$' } }) $"exposition: ($name) has a label prometheus refuses"
        let samples = $rows | each {|row|
            let labels = $row.labels | items {|k, v| $'($k)="(label-value $v)"' } | str join ","
            let braces = if ($labels | is-empty) { "" } else { $"{($labels)}" }
            $"($name)($braces) ($row.value)"
        }
        [$"# HELP ($name) ($HELP | get $name)" $"# TYPE ($name) ($rows.0.type)"] ++ $samples | str join "\n"
    } | str join "\n" | $in + "\n"

    let samples = $text | lines | where {|l| $l != "" and not ($l | str starts-with "#") }
    assert equal ($samples | length) ($given | length) "exposition: a row without its sample line"
    $text
}

# Replaces path in one rename from a temporary file beside it, so a reader never sees half a file.
def save-atomic [path: path, mode: string]: string -> nothing {
    let text = $in
    assert ($mode in ["600" "644"]) $"save-atomic: mode ($mode), nobody but the owner may write a metrics file"
    assert ($text != "") $"save-atomic: nothing to write into ($path)"
    let tmp = ^mktemp --tmpdir=($path | path dirname) $".($path | path basename).XXXXXX" | str trim
    assert equal ($tmp | path dirname) ($path | path dirname) "save-atomic: a rename across directories may copy"
    try {
        $text | save --force $tmp
        ^chmod $mode $tmp
        ^mv --force $tmp $path
    } catch {|e| rm --force $tmp; $e.raw }
}

def metric [name: string, type: string, labels: record, value: any]: nothing -> record {
    assert ($name in $HELP) $"metric: ($name) has no HELP"
    assert ($type in [gauge counter]) $"metric: ($name) is a ($type)"
    # prometheus' naming, which rate() users and the homelab's rules go by
    assert equal ($name | str ends-with _total) ($type == counter) $"metric: ($name) is named against its type ($type)"
    assert (number $value) $"metric: ($name) is ($value | to nuon), no number"
    {name: $name, type: $type, labels: $labels, value: $value}
}

# One run log as {verb, time, ok, errors}, null while still written; an `exit` run has no end record for its top span.
def run-record [file: path, newest: bool]: nothing -> any {
    # each run file's failures lie beside it under another suffix: without this one it would be read as its own
    assert ($file | str ends-with .jsonl) $"run-record: ($file) is no run log"
    let records = try { open --raw $file | lines | where $it != "" | each { from json } } catch { return null }
    let run = $records | where kind? == "run" | get --optional 0

    if $run == null { return null }
    let tops = $records | where {|r| $r.kind? == "span" and $r.phase? == "end" and $r.parent? == "" }
    let finished = ($records | any { $in.kind? == "summary" }) or ($tops | is-not-empty)

    # the newest log without a summary or end may be a run in progress; an older one exited early
    if $newest and not $finished { return null }
    let errors = $records | where level? in [ERROR PANIC] | length

    let failed_file = [failures install-failures] | any {|suffix|
        let side = $file | str replace --regex '\.jsonl$' $".($suffix)"
        ($side | path exists) and (open --raw $side | str trim | is-not-empty)
    }
    {
        verb: ($run.target? | default "" | str replace --regex '^system ' '' | split row " " | first)
        time: ($records | last | get time | into datetime | into int | $in // 1_000_000_000)
        ok: ($errors == 0 and not $failed_file and ($tops | all { $in.outcome? == "ok" }))
        errors: $errors
    }
}

# Each verb's last run and last ok run from dot's run logs, and the ERROR records of the newest apply or sync.
def run-metrics [dir: path, layer: string]: nothing -> list<record> {
    assert ($layer in [system user]) $"run-metrics: no layer ($layer)"
    if not ($dir | path exists) { return [] }
    let files = ls $dir | where name ends-with ".jsonl" | sort-by name | last $RUNS_READ | get name

    # a read-only run (status, plan) may start during an apply or sync: newest is the newest run that can change things
    let read_only = if ($files | is-empty) { [] } else {
        ^grep --files-with-matches --fixed-strings '"read_only":true' ...$files | complete | get stdout | lines
    }

    let newest = $files | where $it not-in $read_only | last 1
    let runs = $files | each {|file| run-record $file ($file in $newest) } | compact | where verb != ""

    let per_verb = $runs | group-by verb | items {|verb, rows|
        let last = $rows | last
        let last_ok = $rows | where ok | get --optional time | last

        [
            (metric dot_run_last_timestamp_seconds gauge {layer: $layer, verb: $verb} $last.time)
            (metric dot_run_last_ok gauge {layer: $layer, verb: $verb} (if $last.ok { 1 } else { 0 }))
        ] ++ (if $last_ok == null { [] } else {
            [(metric dot_run_last_success_timestamp_seconds gauge {layer: $layer, verb: $verb} $last_ok)]
        })
    } | flatten
    # root's part of a dot apply is its config stage
    let failures = $runs | where verb in [apply sync config] | last 1 | each {|run|
        metric dot_run_failures gauge {layer: $layer} $run.errors
    }
    let rows = $per_verb ++ $failures
    assert ($rows | all { $in.labels.layer == $layer }) $"run-metrics: a row outside the ($layer) layer"
    assert equal ($rows | select name labels | uniq | length) ($rows | length) "run-metrics: one series twice"
    $rows
}

def number [value: any]: nothing -> bool { ($value | describe) in [int float] }

# Another account's file as text, or null; read as uid, bounded in size and time: the path can be swapped after stat.
def owned-read [file: path, uid: string, max_bytes: int]: nothing -> any {
    assert ($uid =~ '^[0-9]+$') $"owned-read: ($uid | to nuon) is no uid, setpriv would take a login's name"
    assert ($max_bytes > 0) $"owned-read: nothing of ($file) may be read"
    let info = ^stat -c '%u|%F|%s' -- $file | complete | get stdout | str trim | split row "|"

    if ($info | length) != 3 or $info.0 != $uid or $info.1 != "regular file" or ($info.2 | into int) > $max_bytes {
        return null
    }

    let read = (^setpriv $"--reuid=($uid)" $"--regid=($NOBODY_GID)" --clear-groups
        timeout $READ_TIMEOUT head -c ($max_bytes + 1) -- $file | complete)
    # bytes that are not UTF-8 come back as binary, which is no text either
    let text = $read.stdout

    if $read.exit_code != 0 or ($text | describe) != "string" or ($text | str length --utf-8-bytes) > $max_bytes {
        null
    } else { $text }
}

# A login's rows from its runtime dir, `user` set from the file's owner so no account forges another's series.
def user-rows []: nothing -> list<record> {
    assert ($USER_METRICS | all { $in in $HELP }) "user-rows: a login may send a metric without HELP"
    assert not ($USER_METRICS | any { str ends-with _total }) "user-rows: a login's rows are gauges, none a counter"
    assert ("user" not-in $USER_LABELS) "user-rows: a login could name itself another"
    assert ("layer" not-in $USER_LABELS) "user-rows: a login could forge root's layer"
    if not ($RUNTIME_ROOT | path exists) { return [] }
    let found = ls $RUNTIME_ROOT | where type == dir | each {|dir|
        let uid = $dir.name | path basename
        let file = $dir.name | path join $USER_FILE

        if not ($uid =~ '^[0-9]+$') or not ($file | path exists) { return [] }
        let login = ^getent passwd $uid | complete | get stdout | split row ":" | get --optional 0 | default ""
        let text = if $login == "" { null } else { owned-read $file $uid $USER_FILE_MAX }

        if $text == null { return [] }

        try {
            let rows = $text | from json
            if ($rows | describe) !~ '^(list|table)' { return [] }

            $rows | where {|r|
                ($r | describe) =~ '^record' and ($r.name? in $USER_METRICS) and (number $r.value?)
            } | each {|r|
                let given = if ($r.labels? | describe) =~ '^record' { $r.labels } else { {} }

                let labels = $given | transpose key value
                    | where {|kv| $kv.key in $USER_LABELS and (($kv.value | describe) in [string int float]) }
                    | reduce --fold {} {|kv, acc| $acc | insert $kv.key ($kv.value | into string) }

                # a login's dot runs are always the user layer; layer="system" is root's alone
                let labels = if ($r.name | str starts-with dot_run_) { $labels | insert layer user } else { $labels }

                metric $r.name gauge ($labels | insert user $login) $r.value
            }
        } catch { [] }
    } | flatten
    assert ($found | all { ($in.labels.user? | default "") != "" }) "user-rows: a login's row without its login"
    assert ($found | all { $in.labels.layer? != system }) "user-rows: a login's row in root's layer"
    $found
}

# Offload rows from each state {running, last: {<kind>: {exit, seconds, peakMiB, ended}}}; malformed ones add nothing.
export def offload-metrics [up: bool, states: list<any>]: nothing -> list<record> {
    let valid = $states | where {|s|
        ($s | describe) =~ '^record' and ($s.running? | describe) == "int" and ($s.last? | describe) =~ '^record'
    }
    let finished = $valid | each {|s| $s.last | transpose kind job } | flatten | where {|e|
        ($e.kind in $OFFLOAD_KINDS and ($e.job | describe) =~ '^record' and ($e.job.exit? | describe) == "int"
            and (number $e.job.seconds?) and (number $e.job.peakMiB?) and (number $e.job.ended?))
    }
    let per_kind = $finished | group-by kind | items {|kind, rows|
        let job = $rows | sort-by { $in.job.ended } | last | get job
        [
            (metric job_last_exit gauge {kind: $kind} $job.exit)
            (metric job_last_seconds gauge {kind: $kind} $job.seconds)
            (metric job_last_peak_mib gauge {kind: $kind} $job.peakMiB)
        ]
    } | flatten
    assert equal ($per_kind | select name labels | uniq | length) ($per_kind | length) "offload-metrics: one series twice"
    let rows = [
        (metric worker_up gauge {} (if $up { 1 } else { 0 }))
        (metric jobs_running gauge {} ($valid | reduce --fold 0 {|s, acc| $acc + $s.running }))
    ] ++ $per_kind
    assert ($rows | all { $in.type == gauge }) "offload-metrics: a job's row is no counter"
    $rows
}

# Each worker user's state file, only a regular one its uid owns; nothing off an offload target.
def offload-rows []: nothing -> list<record> {
    assert ($OFFLOAD_METRICS | str starts-with $"($OFFLOAD_RUN)/") $"offload-rows: ($OFFLOAD_METRICS) lies outside ($OFFLOAD_RUN)"
    if not ($OFFLOAD_RUN | path exists) { return [] }

    let states = if not ($OFFLOAD_METRICS | path exists) { [] } else {
        ls $OFFLOAD_METRICS | where name =~ '/[0-9]+\.json$' | each {|f|
            let uid = $f.name | path parse | get stem
            try { owned-read $f.name $uid $OFFLOAD_FILE_MAX | from json } catch { null }
        } | compact
    }

    offload-metrics ($OFFLOAD_WORKER | path exists) $states
}

# A field of journalctl's json as text: unprintable bytes make it a list of byte values, too many of them null.
export def journal-text [value: any]: nothing -> string {
    match ($value | describe) {
        "string" => $value
        "list<int>" => ($value | each { char --integer $in } | str join)
        _ => ""
    }
}

# systemd-coredump's journal entries less development and agent crashes: the desktop's own programs dying.
export def crashes-own []: list<record> -> list<record> {
    # journalctl leaves out a field it was not asked for, and an absent one reads as a desktop crash
    for field in [COREDUMP_EXE COREDUMP_CMDLINE COREDUMP_CGROUP COREDUMP_CWD] {
        assert ($COREDUMP_FIELDS =~ $"[=,]($field)\(,|$\)") $"crashes-own: ($field) is not in COREDUMP_FIELDS"
    }

    $in | where {|d|
        let exe = journal-text $d.COREDUMP_EXE?
        let cmdline = journal-text $d.COREDUMP_CMDLINE?
        let cgroup = journal-text $d.COREDUMP_CGROUP?
        let cwd = journal-text $d.COREDUMP_CWD?

        ($exe != "" and $exe !~ $DEV_EXE and $cgroup !~ $AGENT_CGROUP and $cmdline !~ $AGENT_CMDLINE
            and $cwd !~ $AGENT_CWD and not ($exe =~ $SHELL_EXE and $cwd =~ $DEV_EXE))
    }
}

# The desktop's own crashes as the metrics name them: the program and when it died.
export def crashes-desktop []: list<record> -> list<record> {
    let own = $in | crashes-own
    assert ($own | all { (journal-text $in.COREDUMP_EXE) != "" }) "crashes-desktop: a crash without its program"
    assert ($own | all { "__REALTIME_TIMESTAMP" in $in }) "crashes-desktop: a crash without its time"

    $own | each {|d|
        let time = ($d.__REALTIME_TIMESTAMP | into int) // 1_000_000
        {program: (journal-text $d.COREDUMP_EXE | path basename), time: $time}
    }
}

def "main system" []: nothing -> nothing {
    let days = $CRASH_WINDOW | parse --regex '^-(?<n>\d+)d$' | get --optional 0.n
    let crash_help = $HELP.desktop_crash_last_timestamp_seconds
    assert ($crash_help | str ends-with $"in ($days) days") $"desktop-metrics: HELP names another window than ($CRASH_WINDOW)"
    let denied = ^journalctl -k -b --no-pager -o cat --grep 'apparmor="DENIED"' | complete | get stdout | lines
        | each { parse --regex 'profile="(?<profile>[^"]+)"' | get --optional 0.profile } | compact

    let apparmor = $denied | uniq --count | each {|row|
        metric apparmor_denials_total counter {profile: $row.value} $row.count
    }
    let dumps = ^journalctl $COREDUMP_MESSAGE --since $CRASH_WINDOW -o json $COREDUMP_FIELDS --no-pager | complete

    let crashes = if $dumps.exit_code != 0 {
        print --stderr $"desktop-metrics: core dumps not read: ($dumps.stderr | str trim)"
        []
    } else {
        $dumps.stdout | lines | each { from json } | crashes-desktop
            | group-by program | items {|program, rows|
                metric desktop_crash_last_timestamp_seconds gauge {program: $program} ($rows.time | math max)
            }
    }

    (run-metrics $SYSTEM_RUNS system) ++ $apparmor ++ $crashes ++ (user-rows) ++ (offload-rows) | exposition
    | save-atomic ($DIR | path join desktop.prom) "644"
}

def check-rows []: nothing -> list<record> {
    # by path: graphviz's dot is on every PATH, and a user unit's may lack ~/.local/bin, where this dot is linked
    let dot = $nu.home-dir | path join .local bin dot
    # exits 1 on a failed check, so only output that is no status fails the run, and with it this unit
    let status = ^$dot status --json | complete

    let counts = try { $status.stdout | from json | get checks } catch {
        error make {msg: $"dot status --json gave no status \(exit ($status.exit_code)\): ($status.stderr | str trim)"}
    } | group-by check | items {|check, rows|
        let failed = $rows | where level == FAIL and not $it.pending | length
        let pending = $rows | where pending | length
        assert ($failed + $pending <= ($rows | length)) $"check-rows: ($check) counted a row as failed and pending"

        [
            (metric dot_check_failed gauge {check: $check} $failed)
            (metric dot_check_pending gauge {check: $check} $pending)
        ]
    } | flatten
    assert ($counts | all { $in.name in $USER_METRICS }) "check-rows: root drops a name outside USER_METRICS"
    assert ($counts | all { ($in.labels | columns) == [check] }) "check-rows: root drops a label outside USER_LABELS"
    $counts
}

# changed: the newest end of a run that can change what the checks see, null before any
def check-rows-cached [cache: path, changed: any]: nothing -> list<record> {
    let counted = try { ls $cache | get 0.modified | into int | $in // 1_000_000_000 } catch { null }
    let age_max = $CHECKS_REFRESH | into int | $in // 1_000_000_000
    # the 5-minute timer's runs in between are what the cache is for
    assert ($age_max > 300) $"check-rows-cached: ($age_max) s keeps no rows between two runs"
    let now = date now | into int | $in // 1_000_000_000
    let fresh = $counted != null and $now - $counted < $age_max and ($changed == null or $changed < $counted)
    if $fresh { return (open $cache) }

    let rows = check-rows
    $rows | to json --raw | save-atomic $cache "600"
    $rows
}

def "main user" []: nothing -> nothing {
    assert ($CHECKS_FILE != $USER_FILE) "desktop-metrics: the cached checks would replace what root reads"
    assert ("status" not-in $VERBS_CHANGING) "desktop-metrics: a status run would expire the checks it counts"
    let state = $env.XDG_STATE_HOME? | default ($nu.home-dir | path join .local state)
    let listed = ^systemctl --user --failed --plain --no-legend | complete

    let failed = if $listed.exit_code != 0 {
        print --stderr $"desktop-metrics: failed units not read: ($listed.stderr | str trim)"
        []
    } else {
        [(metric desktop_failed_units gauge {manager: user} ($listed.stdout | lines | where $it != "" | length))]
    }
    let runtime = $env.XDG_RUNTIME_DIR? | default ($RUNTIME_ROOT | path join (^id -u | str trim))
    let runs = run-metrics ($state | path join dotfiles runs) user
    assert ($runs ++ $failed | all { $in.name in $USER_METRICS }) "desktop-metrics: root drops a name outside USER_METRICS"
    let ends = $runs | where name == dot_run_last_timestamp_seconds and labels.verb in $VERBS_CHANGING | get value
    let changed = if ($ends | is-empty) { null } else { $ends | math max }

    (
        $runs
        ++ (check-rows-cached ($runtime | path join $CHECKS_FILE) $changed)
        ++ $failed
        | to json --raw
        | save-atomic ($runtime | path join $USER_FILE) "600"
    )
}

def main []: nothing -> nothing { print --stderr "usage: desktop-metrics system|user"; exit 2 }
