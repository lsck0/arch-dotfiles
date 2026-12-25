#!/usr/bin/env -S nu --no-config-file

use std/assert

const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join scripts lib proc.nu) [notify notify-on-change]
use ($REPO | path join scripts lib state.nu) [xdg file-lines save-atomic]

const EXIT_NO_UPDATES = 2

def main []: nothing -> nothing {
    if (is-admin) { error make {msg: "update-check: a user unit, run as root it leaves root's files in the user's state"} }
    let state = xdg state update-check
    mkdir $state

    let check = ^checkupdates --nocolor | complete

    if $check.exit_code not-in [0 $EXIT_NO_UPDATES] {
        print --stderr $"update-check: checkupdates failed \(($check.exit_code)\), trying again tomorrow"
        return
    }

    let updates = $check.stdout | lines | where $it != ""

    let audit = if (which arch-audit | is-empty) { {exit_code: 0, stdout: ""} } else {
        ^arch-audit --upgradable --quiet | complete
    }

    let audited = $state | path join advisories

    # a failed audit keeps the last one's advisories for what is still to update: neither it nor the recovery is news
    let advisories = if $audit.exit_code == 0 {
        let found = $audit.stdout | lines | where $it != ""
        $found | str join "\n" | save-atomic $audited
        # the answer the next failed audit falls back to
        assert equal (file-lines $audited) $found $"update-check: ($audited) does not hold this audit"
        $found
    } else {
        print --stderr "update-check: arch-audit failed, using its last answer"
        let pending = $updates | each { split row " " | first }
        file-lines $audited | where {|a| ($a | split row --regex '[<>=]' | first) in $pending }
    }

    let digest = $updates ++ ["--"] ++ $advisories | str join "\n" | hash sha256

    notify-on-change ($state | path join last) $digest {
        if ($updates | is-empty) { return true }
        let security = if ($advisories | is-empty) { "" } else { $"\nsecurity fixes for: ($advisories | str join ' ')" }
        let urgency = if ($advisories | is-empty) { "low" } else { "normal" }
        notify updates "Updates available" $"($updates | length) packages, dot sync installs them($security)" --urgency $urgency
    }
}
