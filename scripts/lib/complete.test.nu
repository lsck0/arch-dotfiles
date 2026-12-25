#!/usr/bin/env -S nu --no-config-file
# What Tab offers after each kind of word, and that no word typed at the prompt crashes it.
use std/assert

const DOT = path self ../dot.nu

def candidates [words: list<string>]: nothing -> list<string> {
    let run = with-env {DOT_SYSTEM: skip} { ^nu --no-config-file $DOT internal complete ...$words | complete }
    assert equal $run.exit_code 0 $"complete ($words | to nuon): ($run.stderr | str trim)"
    assert equal ($run.stderr | str trim) "" $"complete ($words | to nuon): prints into the prompt"
    $run.stdout | lines | each { split row "\t" | first }
}

def main []: nothing -> nothing {
    let cases = [
        [words wants lacks];
        [[""] [apply status set] [core/git]]
        [[apply ""] [core/git] [apply]]
        [[apply core/git ""] [core/tmux] []]
        [[apply --force ""] [core/git] []]
        [[apply --force=x ""] [core/git] []]
        [[apply core/git "--"] [--force --help] [core/tmux]]
        [[nonsense "x"] [] [core/git]]
        [[apply "-" ""] [core/git] []]
        [[apply "=" ""] [core/git] []]
    ]

    for c in $cases {
        let got = candidates $c.words
        for want in $c.wants { assert ($want in $got) $"complete ($c.words | to nuon): no ($want) in ($got | first 5 | to nuon)" }
        for lack in $c.lacks { assert ($lack not-in $got) $"complete ($c.words | to nuon): offers ($lack)" }
    }
}
