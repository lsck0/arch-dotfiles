#!/usr/bin/env -S nu --no-config-file

use std/assert

const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join scripts lib proc.nu) [notify notify-on-change]
use ($REPO | path join scripts lib state.nu) [xdg]

const DOT = $REPO | path join scripts dot.nu
const SHOWN_LINES = 5
const SHOWN_WIDTH = 160

def main []: nothing -> nothing {
    assert ($DOT | path exists) $"doctor-check: no ($DOT)"
    let state = xdg state doctor
    mkdir $state

    let run = ^nu --no-config-file $DOT status --json | complete
    print --stderr --no-newline $run.stderr
    if $run.exit_code > 1 { exit $run.exit_code }

    # pending work (an apply, a reboot, packages) is no finding: the next sync clears it; a crash's empty output fails here
    let checks = $run.stdout | from json | get checks
    assert ($checks | is-not-empty) "doctor-check: dot status ran no check, which would read as healthy"
    let findings = $checks | where level == FAIL and not pending | each { $"($in.check): ($in.text)" }
    let digest = $findings | str replace --all --regex '[0-9]+' N | str join "\n" | hash sha256

    notify-on-change ($state | path join notified) $digest {
        if ($findings | is-empty) { return true }
        let body = $findings | first $SHOWN_LINES | str substring 0..<$SHOWN_WIDTH | append "dot status shows them all"
        notify doctor $"Doctor: ($findings | length) findings" ($body | str join "\n")
    }
}
