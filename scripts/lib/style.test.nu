#!/usr/bin/env -S nu --no-config-file
# Each style rule flags its cases and leaves the lines it must leave alone.

use std/assert
use state.nu [tmp-dir-run]
use style.nu [
    LINE_COLUMNS_MAX FUNCTION_LINES_MAX LONG_ALLOWED NAME_GATES BARE_DOWNLOAD ATTRIBUTION
    functions-find assertions-count style-find and-lists-find undefined-find
]

const REPO = path self ../..

def functions-check []: nothing -> nothing {
    let cases = [
        [language text wants];
        [nu "def a [] {\n    1\n}\n\nexport def \"main b\" [\n    x: int\n]: int -> int {\n    $x\n}\n" [[name line length]; [a 1 3] ["main b" 5 5]]]
        [nu "def --env one [] { 1 }\nlet x = 1\n" [[name line length]; [one 1 2]]]
        [py "class A:\n    def b(self):\n        return 1\n\n    async def c(self):\n        return 2\n" [[name line length]; [b 2 5] [c 5 2]]]
        [py "def a():\n    x = \"\"\"\ntext\n\"\"\"\n    return x\n\n\ndef b():\n    pass\n" [[name line length]; [a 1 7] [b 8 2]]]
        [lua "local function a()\n    return 1\nend\n" [[name line length]; [a 1 3]]]
        [qml "    function a(x) {\n        return x\n    }\n" [[name line length]; [a 1 3]]]
        [js "// function none() {}\n" []]
    ]

    for c in $cases {
        let got = functions-find $c.text $c.language
        assert equal ($got | select --optional name line) ($c.wants | select --optional name line) $"functions in ($c.language)"
        assert ($got | all {|f| $f.length >= 1 }) $"a function without a line in ($c.language)"
    }
}

def assertions-check []: nothing -> nothing {
    let cases = [
        [language text wants];
        [nu "use std/assert\nassert (true)\n# assert (false)\nerror make {msg: x}\ndie x\nif $a { fail x }\nlet fail = 1\n" 4]
        [py "assert a\n# assert b\nraise ValueError\n" 2]
        [lua "assert(a)\n-- assert(b)\nerror(\"x\")\n" 2]
        [js "console.assert(a)\n// console.assert(b)\nthrow new Error(\"x\")\n" 2]
    ]

    for c in $cases { assert equal (assertions-count $c.text $c.language) $c.wants $"assertions in ($c.language)" }
}

def file-check []: nothing -> nothing {
    let body = 1..$FUNCTION_LINES_MAX | each { "    1" } | str join "\n"
    let long = $"def long [] {\n($body)\n}\n"
    let wide = 1..($LINE_COLUMNS_MAX + 1) | each { "x" } | str join

    let found = style-find a.nu $long
    assert ($found | any { str contains "long has" }) $"the long function passed: ($found | to nuon)"
    assert ($found | any { str contains "0 assertions for 1 functions, wants 2" }) $"the bare function passed: ($found | to nuon)"
    assert equal (style-find a.sh $"($wide)\n" | length) 1 "a wide line passed"
    assert equal (style-find a.sh $"($wide | str substring 1..)\n") [] "a line at the limit was flagged"
    assert equal (style-find a.nu "def a [] { assert true; error make {msg: x} }\ndef b [] {}\n" | length) 1 "a line counts once"
    assert equal (style-find a.js $"// Generated from x. Don't edit it.\n($wide)\n") [] "a generated file was measured"
    assert equal (style-find a.js $"// generated below\n($wide)\n" | length) 1 "a word alone made a file generated"
    assert equal (style-find a.md $wide) [] "markdown was measured"

    for l in $LONG_ALLOWED {
        let text = open --raw ($REPO | path join $l.file)
        let own = functions-find $text ($l.file | path parse | get extension) | where name == $l.name
        assert ($own | is-not-empty) $"LONG_ALLOWED names ($l.name), which ($l.file) no longer has"
        assert (($own | get length | math max) >= $FUNCTION_LINES_MAX) $"LONG_ALLOWED names ($l.name), which is short now"
    }
}

def patterns-check []: nothing -> nothing {
    # split, or the rule finds this file
    let attributed = "Co-Authored-" + "By: x"
    let cases = [
        [pattern text wants];
        [$BARE_DOWNLOAD "^curl -fsSL -o $part $url" true]
        [$BARE_DOWNLOAD "^curl --output $part $url" true]
        [$BARE_DOWNLOAD "wget -O x $url" true]
        [$BARE_DOWNLOAD "curl -fs -m 5 -o /dev/null $url" false]
        [$BARE_DOWNLOAD "curl -fsSL $url" false]
        [$ATTRIBUTION $attributed true]
        [$ATTRIBUTION "the co-authored paper" false]
        [($NAME_GATES.0.pattern) "if (whoami) == x" true]
        [($NAME_GATES.1.pattern) "if $env.USER == x" true]
        [($NAME_GATES.1.pattern) "let user = $env.USER" false]
        [($NAME_GATES.2.pattern) "if (sys host | get hostname) == 'pc' {" true]
        [($NAME_GATES.2.pattern) "$hostname in $desktops" false]
    ]

    for c in $cases { assert equal ($c.text =~ $c.pattern) $c.wants $"($c.pattern) on ($c.text)" }
}

def and-lists-check []: nothing -> nothing {
    let cases = [
        [name text wants];
        ["a statement" "set -e\nmake && install\n" [2]]
        ["without set -e" "make && install\n" []]
        ["a test in front" "set -e\n[[ -f x ]] && rm x\n" []]
        ["a condition" "set -e\nif a && b; then c; fi\n" []]
        ["a fallback" "set -e\na && b || c\n" []]
        ["awk's own" "set -e\nx=$(awk '\n    a && b { print }\n' file)\n" []]
    ]

    for c in $cases { assert equal (and-lists-find $c.text) $c.wants $c.name }
}

def undefined-check []: nothing -> nothing {
    tmp-dir-run {|dir|
        let file = $dir | path join a.nu
        "def known [] { ls }\nknown\n^true\nsystemctl status\nshared\n" | save $file
        assert equal (undefined-find $file [] | select name line) [[name line]; [systemctl 4] [shared 5]] "the bare external"
        "use lib.nu *\nshared\nother\n" | save --force $file
        assert equal (undefined-find $file [shared] | get name) [other] "a star import's name"
        "use dir/lib.nu\nlib run\nother\n" | save --force $file
        assert equal (undefined-find $file [] | get name) [other] "a module imported whole"
    }
}

def main []: nothing -> nothing {
    functions-check
    assertions-check
    file-check
    patterns-check
    and-lists-check
    undefined-check
    assert ($NAME_GATES | all {|g| $g.why | is-not-empty }) "a name gate without its reason"
}
