#!/usr/bin/env -S nu --no-config-file

# expanded first: called through its ~/.local/bin link, path self alone is the link's dir
const PICKER = path self | path expand | path dirname --num-levels 5 | path join configs desktop hyprland scripts picker.nu

use std/assert

# Pick a shimeji from `shimejictl list` and summon it.
def main []: nothing -> nothing {
    assert ($PICKER | path exists) $"spawn-shimeji: no picker at ($PICKER), it would read as a cancelled pick"
    let picked = ^shimejictl list | lines | skip 1 | str replace --regex '^[0-9]+: ' '' | str join "\n"
        | do { ^$PICKER -p Shimeji } | complete | get stdout | str trim
    assert ($picked !~ '\n') $"spawn-shimeji: one shimeji a pick, not ($picked)"
    if $picked != "" { ^shimejictl summon $picked }
}
