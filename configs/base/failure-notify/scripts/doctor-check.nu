#!/usr/bin/env -S nu --no-config-file

const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join scripts lib proc.nu) [notify]
use ($REPO | path join scripts lib state.nu) [xdg file-trim]

const DOT = $REPO | path join scripts dot.nu
const SHOWN_LINES = 5
const SHOWN_WIDTH = 160

def main []: nothing -> nothing {
    let state = xdg state doctor
    mkdir $state

    let run = ^nu --no-config-file $DOT status --json | complete
    print --stderr --no-newline $run.stderr
    if $run.exit_code > 1 { exit $run.exit_code }

    # pending work (an apply, a reboot, packages) is no finding: the next sync clears it; a crash's empty output fails here
    let findings = $run.stdout | from json | get checks | where level == FAIL and not pending | each { $"($in.check): ($in.text)" }
    let digest = $findings | str replace --all --regex '[0-9]+' N | str join "\n" | hash sha256
    let notified = $state | path join notified
    if $digest == (file-trim $notified) { return }

    if ($findings | is-not-empty) {
        let body = $findings | first $SHOWN_LINES | str substring 0..<$SHOWN_WIDTH | append "dot status shows them all"
        # no notification daemon yet: unrecorded, so the next run tries again
        let title = $"Doctor: ($findings | length) findings"
        if not (notify doctor $title ($body | str join "\n")) { return }
    }

    $digest | save --force $notified
}
