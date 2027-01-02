#!/usr/bin/env -S nu --no-config-file
# No declared names resolve to no packages, never all of pacman -Q; a corrupt ledger keeps what it still holds.
use ledger.nu [packages-resolve packages-convergence ledger-get ledger-set ledger-file ledger-units ledger-packages]
use std/assert

def corrupt-cases []: nothing -> nothing {
    let dir = mktemp --directory --tmpdir dot-ledger-test.XXXXXX

    with-env {XDG_STATE_HOME: $dir, DOT_LAYER: user} {
        let file = ledger-file
        mkdir ($file | path dirname)

        let cases = [
            [name bytes wants];
            ["whole" ("migration a\nmigration b\npkg x\n" | into binary) [a b]]
            ["last line cut off" ("migration a\nmigration b\nmigration c-cut" | into binary) [a b]]
            ["no utf-8" (0x[00 ff 7b 0a] | bytes add --end ("migration a\n" | into binary)) [a]]
            ["empty" 0x[] []]
        ]

        for c in $cases {
            $c.bytes | save --force --raw $file
            let got = ledger-get migration
            assert equal $got $c.wants $"ledger ($c.name): got ($got | to nuon)"
        }

        "migration a\nmigration b-cut" | save --force $file
        ledger-set pkg [x]
        assert equal (open --raw $file) "migration a\npkg x\n" "ledger: a set after a cut-off line wrote it back"
        "migration a\nmigration b-cut" | save --force $file
        let run = $dir | path join run.jsonl
        with-env {DOT_RUN_FILE: $run, DOT_RUN_ID: test} { ledger-get migration; ledger-get pkg; ledger-get migration } | ignore
        let warned = open --raw $run | lines | where ($it | str contains "cut off") | length
        assert equal $warned 1 $"ledger: a cut-off line warned ($warned) times in one run"
        rm $file
        assert equal (ledger-get migration) [] "ledger: no file, nothing recorded"
    }

    rm --recursive --force $dir
}

def units-cases []: nothing -> nothing {
    let dir = mktemp --directory --tmpdir dot-ledger-test.XXXXXX
    let repo = $dir | path join repo
    let module = $repo | path join configs g m

    mkdir $module ($repo | path join scripts) ($repo | path join skills) ($dir | path join bin)
    "unit-enable foo.service" | save ($module | path join mod.nu)
    "systemctl start bar.timer" | save ($repo | path join scripts run.nu)
    let records = $dir | path join state dotfiles modules
    mkdir ($records | path join skills)

    {outputs: [{kind: unit, target: hook-x.service, state: enabled} {kind: unit, target: off.service, state: disabled}]} | to nuon
    | save ($records | path join skills link.nuon)

    # is-enabled answers enabled for each unit; nothing is enabled outside dot
    "#!/bin/sh
[ "$2" = is-enabled ] || exit 0
shift 2
for u in "$@"; do echo enabled; done
" | save ($dir | path join bin systemctl)

    ^chmod +x ($dir | path join bin systemctl)
    let modules = [[id dir]; [g/m $module] [skills ($repo | path join skills)]]

    with-env {XDG_STATE_HOME: ($dir | path join state), DOT_LAYER: user, DOTFILES_UNATTENDED: 1, PATH: ($env.PATH | prepend ($dir | path join bin))} {
        let got = ledger-units $repo $modules user
        assert equal $got.owned [bar.timer foo.service hook-x.service] $"ledger-units: owned ($got.owned | to nuon)"
        assert equal $got.dropped [] $"ledger-units: dropped ($got.dropped | to nuon)"
        assert equal (ledger-get unit) ["user bar.timer" "user foo.service" "user hook-x.service"] "ledger-units: ledger written"

        "#!/bin/sh\necho 'Failed to connect to user scope bus' >&2\nexit 1\n" | save --force ($dir | path join bin systemctl)
        assert equal (ledger-units $repo $modules user) {owned: $got.owned, dropped: [], by_hand: []} "ledger-units without a bus"
        assert equal (ledger-get unit | length) 3 "ledger-units without a bus: the ledger lost units"
    }

    rm --recursive --force $dir
}

# A recorded package no module declares goes, one in packages_keep stays; pacman stubbed, its removals written down.
def keep-cases []: nothing -> nothing {
    let dir = mktemp --directory --tmpdir dot-ledger-test.XXXXXX
    mkdir ($dir | path join bin)
    "#!/bin/sh
case \"$1\" in
-Qdttq) printf 'dropped\\nkept\\n' ;;
-Qq | -Qqe) if [ $# -gt 1 ]; then echo bash; else printf 'bash\\ndropped\\nkept\\n'; fi ;;
-Rns) echo \"$@\" >> \"$REMOVED\" ;;
-T | -Qg | -Sg) exit 1 ;;
esac
" | save ($dir | path join bin pacman)
    ^chmod +x ($dir | path join bin pacman)
    let removed = $dir | path join removed

    let path = $env.PATH | prepend ($dir | path join bin)
    with-env {XDG_STATE_HOME: ($dir | path join state), DOT_LAYER: user, REMOVED: $removed, PATH: $path} {
        mkdir (ledger-file | path dirname)
        ledger-set pkg [bash dropped kept]
        ledger-packages [bash] [kept] true
        assert equal (open --raw $removed | lines) ["-Rns --noconfirm dropped"] "ledger-packages: removed the wrong packages"
        assert equal (ledger-get pkg) [bash] "ledger-packages: the ledger still claims what it removed or the platform keeps"
    }

    rm --recursive --force $dir
}

def main []: nothing -> nothing {
    corrupt-cases
    units-cases
    keep-cases
    assert equal (packages-resolve []) [] "no declared packages resolved to installed ones"
    if (which pacman | is-empty) { return }
    let none = packages-convergence [] []
    assert equal $none.remove [] $"nothing declared offers ($none.remove | length) packages for removal"
    let unknown = packages-convergence [dot-test-no-such-package] []
    assert equal $unknown.remove [] $"nothing resolved offers ($unknown.remove | length) packages for removal"
}
