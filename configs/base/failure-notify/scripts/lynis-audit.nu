#!/usr/bin/nu --no-config-file

use std/assert

const REPORT = "/var/log/lynis-report.dat"
const WARNINGS_SHOWN = 5
# a file's time comes from the kernel's coarse clock, a tick behind the one date reads
const CLOCK_COARSE = 1sec

def main []: nothing -> nothing {
    # a failed run leaves the previous report in place, which must not be logged as this run's
    let start = date now
    let run = ^lynis audit system --cronjob --quiet | complete

    if $run.exit_code != 0 {
        print --stderr --no-newline $run.stderr
        exit $run.exit_code
    }

    if (ls $REPORT | get 0.modified) < $start - $CLOCK_COARSE { error make {msg: $"lynis went through but left the old ($REPORT)"} }
    let report = open --raw $REPORT | lines
    let index = $report | where ($it | str starts-with "hardening_index=") | str replace "hardening_index=" ""
        | get --optional 0 | default unknown
    let warnings = $report | where ($it | str starts-with "warning[]=") | str replace "warning[]=" ""
        | each { split row "|" | first 2 | str join " " }

    let shown = if ($warnings | is-empty) { "" } else { $": ($warnings | first $WARNINGS_SHOWN | str join '; ')" }
    let body = $"hardening index ($index), ($warnings | length) warnings($shown)"
    # logger writes one journal entry per line, and system-notify shows one card per entry
    assert ($body !~ "\n") $"lynis-audit: the summary has several lines: ($body)"

    ^logger -t dotfiles-health -p user.notice $"Lynis audit: ($body) \(lynis show details <test>\)"
}
