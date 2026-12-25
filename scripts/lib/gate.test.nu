#!/usr/bin/env -S nu --no-config-file
# Each pattern flags its cases and leaves the lines it must leave alone; simulation knobs stay out of the engine.
use gate.nu [
    interpolation-words-find patterns-find NU_PITFALLS LINKED_RELATIVE shebang fail-closed-find FAIL_CLOSED
    linked-scripts test-warnings platform-options-errors lint-sim-knobs wrapped-typed-find umask-racers-find
]
use std/assert

const REPO = path self ../..

# Each case's answer, from the closure given the case, against its wants.
def cases-check [what: string, cases: table, answer: closure]: nothing -> nothing {
    for c in $cases {
        let got = do $answer $c
        assert equal $got $c.wants $"($what), ($c.name): got ($got | to nuon), wants ($c.wants | to nuon)"
    }
}

def pitfalls-check [] {
    let cases = [
        [name text wants];
        ["else on its own line" "if $a {\n    1\n}\nelse {\n    2\n}" [4]]
        ["else indented on its own line" "    }\n    else if $b { 2 }" [2]]
        ["else after the brace" "if $a { 1 } else { 2 }" []]
        ["else in a comment" "# else here is prose" []]
        ["elsewhere" "let elsewhere = 1" []]
        # split, or this file trips the rule it tests
        ["exec with a caret" ("exec " + "^hyprland") [1]]
        ["clean" "let x = 1\nprint $x" []]
    ]

    cases-check pitfalls $cases {|c| patterns-find $c.text $NU_PITFALLS | get --optional n | default [] }
}

# A read that ends inside a multi-byte character past the first line still shows the shebang.
def shebang-check [] {
    let cut = "#!/usr/bin/env -S nu --no-config-file\n# Gr" | into binary | bytes add --end 0x[c3]

    let cases = [
        [name head wants];
        ["cut after the first line" $cut "#!/usr/bin/env -S nu --no-config-file"]
        ["one line" ("#!/bin/sh" | into binary) "#!/bin/sh"]
        ["no shebang" ("# a comment\n" | into binary) ""]
        ["empty" 0x[] ""]
    ]

    cases-check shebang $cases {|c| shebang $c.head }
}

def fail-closed-check [] {
    let old = ("let tor = $TOR | path exists\n(if $policy == lockdown-tor and $tor {\n    unit-enable fw-egress.service\n"
        + "} else {\n    unit-disable fw-egress.service --now\n})")

    let cases = [
        [name code wants];
        ["policy only" "if $policy != lockdown-tor {\n    ok systemctl stop fw-egress.service | ignore\n}" 0]
        ["enabled, never off" "(unit-enable fw-egress.service)" 0]
        ["off on the path" "const TOR = \"/usr/bin/tor\"\nif not ($TOR | path exists) {\n    ok systemctl stop fw-egress.service\n}" 1]
        ["off through a let and an else" $"const TOR = \"/usr/bin/tor\"\n($old)" 1]
        ["const list on one line"
            "const UNITS = [fw-lockdown.service fw-egress.service]\nif (which tor | is-empty) { $UNITS | each {|u| unit-disable $u } }" 1]
        ["const list over lines"
            "const UNITS = [fw-egress.service]\nif (which tor | is-empty) {\n    $UNITS | each {|u|\n        unit-mask $u\n    }\n}" 1]
        ["gate only in comments"
            "# fw-egress stays on without /usr/bin/tor\nif $policy != lockdown-tor { unit-disable fw-egress.service } # not on which tor" 0]
        ["gate elsewhere in the file"
            "const TOR = \"/usr/bin/tor\"\nif ($TOR | path exists) { start-tor }\nif $policy == off { unit-disable fw-egress.service }" 0]
        ["another unit off" "if (which tor | is-empty) { unit-disable fw-inbound.service }\n(unit-enable fw-egress.service)" 0]
    ]

    cases-check "fail closed" $cases {|c| fail-closed-find $REPO [{file: configs/base/nftables/mod.nu, text: $c.code}] | length }
    let empty = mktemp --directory --tmpdir dot-fail-closed-test-XXXXXX
    let lost = fail-closed-find $empty [] | length

    rm --recursive --force $empty
    assert equal $lost ($FAIL_CLOSED | length) $"fail closed, no escape files: ($lost) findings, wants ($FAIL_CLOSED | length)"
}

# What a linked script may not write, and the forms that follow the link.
def linked-relative-check [] {
    let cases = [
        [name text wants];
        ["relative use" "use lib/shell.nu *" [1]]
        ["parent use" "export use ../common.nu [x]" [1]]
        ["dot source" "source ./env.nu" [1]]
        ["std use" "use std/assert" []]
        ["use joined to an expanded dir" "use ($HERE | path join lib/shell.nu) *" []]
        ["relative const" "const REPO = path self ../../.." [1]]
        ["dirname without expand" "const HERE = path self | path dirname" [1]]
        ["expanded dirname" "const REPO = path self | path expand | path dirname --num-levels 4" []]
        ["bare self" "const SELF = path self" []]
        ["own name" "const NAME = path self | path basename" []]
        ["in a comment" "# use lib/shell.nu" []]
    ]

    cases-check linked $cases {|c| patterns-find $c.text $LINKED_RELATIVE | get --optional n | default [] }
    let linked = linked-scripts | each { path relative-to $REPO }

    for f in [configs/base/apparmor/scripts/aa.nu configs/desktop/quickshell/config/scripts/capture.nu scripts/dot.nu] {
        assert ($f in $linked) $"linked scripts miss ($f)"
    }

    for f in [scripts/mod.nu scripts/extract.test.nu configs/base/apparmor/mod.nu] {
        assert ($f not-in $linked) $"linked scripts take ($f)"
    }
}

# Only the marked lines of a passing test reach the gate's notes.
def test-warnings-check [] {
    let cases = [
        [name stderr wants];
        ["silent" "" []]
        ["a warning among other output" "starting\npins.test: warn: a/mod.nu:8: pinned 2025-01-29, 656 days old\ndone\n"
            ["pins.test: warn: a/mod.nu:8: pinned 2025-01-29, 656 days old"]]
        ["the word alone" "this would warn: nothing" []]
    ]

    cases-check "test warnings" $cases {|c| test-warnings $c.stderr }
}

# A value another machine's options file holds fails there at load, so lint resolves every file: names, values, enable.
def platform-options-check [] {
    let mode = {type: string, default: a, doc: d, choices: [a b]}

    let modules = [
        [id options selected native];
        [base/x {mode: $mode} true []]
        [base/out {} false []]
    ]

    let cases = [
        [name options wants];
        ["fine" {"base/x": {mode: b, enable: false}} []]
        ["no module" {"base/y": {enable: false}} ["f: base/y is no module"]]
        ["no option" {"base/x": {gone: 1}} ["f: base/x.gone is no option of it"]]
        ["outside the choices" {"base/x": {mode: c}} ['f: base/x.mode: "c" is not one of [a, b]']]
        ["the wrong type" {"base/x": {mode: 1}} ["f: base/x.mode: 1 is int, wants string"]]
        ["on outside the groups" {"base/out": {enable: true}}
            ["f: base/out.enable is true where the machine leaves it off; add its group to the platform's groups"]]
    ]

    cases-check "platform options" $cases {|c| platform-options-errors $modules f $c.options }
}

# A simulation knob in engine code is a finding, in a test or a doc none; the knob spelled out of the lint's sight here.
def sim-knobs-check [] {
    let knob = ["DOT" SIM HANG] | str join "_"
    let repo = mktemp --directory --tmpdir dot-gate-sim-XXXXXX

    ^git -C $repo init --quiet
    mkdir ($repo | path join scripts lib)
    $"let x = $env.($knob)\n" | save ($repo | path join scripts lib engine.nu)
    $"let x = $env.($knob)\n" | save ($repo | path join scripts lib engine.test.nu)
    $"set ($knob) in a test\n" | save ($repo | path join AGENTS.md)
    let got = lint-sim-knobs $repo | each { split row ":" | first 2 | str join ":" }
    rm --recursive --force $repo
    assert equal $got ["scripts/lib/engine.nu:1"] $"sim knobs: ($got | to nuon)"
    assert equal (lint-sim-knobs) [] "sim knobs: the repo's engine branches on one"
}

# A wrapped main's typed parameter is a finding wherever its signature sits; a helper or an untyped rest none.
def wrapped-typed-check [] {
    # assembled, so this file's own lines are no wrapped main
    let def = "def --wrapped"

    let cases = [
        [name text wants];
        ["typed rest" $"($def) main [...args: string] {" [1]]
        ["untyped rest" $"($def) main [...args] {" []]
        ["flag before --wrapped" $"def --env --wrapped main [...args: string] {" [1]]
        ["subcommand, path rest" $"($def) \"main set\" [...coords: path] {" [1]]
        ["typed positional over lines" $"let a = 1\n($def) main [\n    target: string\n    ...args\n] {" [2]]
        ["typed flag only" $"($def) main [...args, --port: int] {" []]
        ["completer" $"($def) main [...a: string@words, --x] {" [1]]
        ["a helper" $"($def) helper [...args: string] {" []]
        ["type in a comment" $"($def) main [...args # note: string\n] {" []]
        ["any" $"($def) main [...rest: any] {" []]
    ]

    cases-check "wrapped main" $cases {|c| wrapped-typed-find $c.text }
}

# A bare word in an interpolation is a call nu makes at runtime; real calls, escapes and plain strings pass.
def interpolation-check [] {
    let cases = [
        [name text wants];
        ["prose in parens" r#'log $"weekly build (Sunday) brings them"'# [[n name]; [1 Sunday]]]
        ["installed binary" r#'print $"read on (more) or (test)"'# [[n name]; [1 more] [1 test]]]
        ["line start" r#'let a = 1
print $"x (
Sunday)"'# [[n name]; [3 Sunday]]]
        ["single quoted" r#'print $'x (see below)''# [[n name]; [1 see]]]
        ["nested" r#'let a = 1
print $"a ($"b (Tuesday)")"'# [[n name]; [2 Tuesday]]]
        ["escaped" r#'log $"weekly build \(Sunday\) brings them"'# []]
        ["builtin" r#'print $"at (date now)"'# []]
        ["pipeline" r#'print $"($x | str join ' ')"'# []]
        ["caret external" r#'print $"(^git rev-parse HEAD)"'# []]
        ["known def" r#'print $"(names-shown $x)"'# []]
        ["plain string" r#'print "weekly (Sunday)"'# []]
    ]

    cases-check interpolation $cases {|c| interpolation-words-find $c.text [names-shown] }
}

# nu's own mkdir and cp are flagged wherever they run; the external, a string and a word in prose are not.
def umask-racers-check [] {
    let cases = [
        [name text wants];
        ["builtin mkdir" "mkdir ($file | path dirname)" [1]]
        ["builtin cp in a closure" "let a = 1\n[1] | each { cp a b }" [2]]
        ["external" "^mkdir -p a\n^cp a b" []]
        ["in a string" "const SEED = 'set -e; mkdir -p x'" []]
        ["helper" "dir-create $dir" []]
    ]

    cases-check "umask race" $cases {|c| umask-racers-find $c.text }
}

def main [] {
    umask-racers-check
    interpolation-check
    sim-knobs-check
    wrapped-typed-check
    platform-options-check
    test-warnings-check
    pitfalls-check
    shebang-check
    fail-closed-check
    linked-relative-check
}
