#!/usr/bin/env -S nu --no-config-file
# run at hyprland login: importing a pack starts the overlay, which only a running session can show

use ../../../../scripts/lib/state.nu [file-lines xdg]
use std/assert

const MARKER = "shimeji-manual-link.done"
const SETTINGS = {BREEDING: false, WINDOW_INTERACTIONS: true}

def main []: nothing -> nothing {
    if (which shimejictl | is-empty) { return }
    let marker = xdg state $MARKER

    # the marker lists imported packs, so later ones (secrets' too) still come in; re-importing only logs it exists
    let done = file-lines $marker

    # private packs live in the secrets submodule, present only on an owner checkout
    let packs = [($env.FILE_PWD | path join .. config) ($env.FILE_PWD | path join .. .. .. secrets state shimeji)]
        | each { glob ($in | path join "*.wlshm") } | flatten | where { ($in | path basename) not-in $done }

    let names = $packs | each { path basename }
    # the marker knows a pack by its name alone
    assert equal ($names | uniq) $names $"packs: two packs of one name, one would never come in: ($names | str join ' ')"
    assert ($names | all { $in !~ '\n' }) "packs: a name of two lines never matches the marker"

    # imports first: only the started overlay writes the config file the settings edit
    if ($packs | is-not-empty) {
        # the overlay makes its config root with a plain mkdir
        mkdir (xdg data)

        # a rejected pack stays out of the marker and is retried next login; the others and the settings still go in
        let ok = $packs | where {|pack| (^shimejictl import $pack | complete).exit_code == 0 }
        let failed = $packs | where $it not-in $ok

        if ($failed | is-not-empty) { print --stderr $"shimeji: import failed: ($failed | path basename | str join ', ')" }

        mkdir ($marker | path dirname)
        $done ++ ($ok | each { path basename }) | uniq | sort | str join "\n" | save --force $marker
    }

    $SETTINGS | items {|key, value|
        let set = ^shimejictl config set $key ($value | into string) | complete
        if $set.exit_code != 0 { print --stderr $"shimeji: config set ($key) failed: ($set.stderr | str trim)" }
    } | ignore
}
