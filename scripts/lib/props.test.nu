#!/usr/bin/env -S nu --no-config-file
# PROPS_SEED fixed by default, a failure prints it; PROPS_CASES=<n> runs more, PROPS_ONLY=<family,...> those alone.
use std/assert
use bootstrap.nu [CMDLINE_TAIL]
use state.nu [text-render file-lines sqlite-snapshot tmp-dir-run]
use log.nu [run-records bounded]
use options.nu [options-nuon-set option-value-errors option-value-parse options-resolve options-to-nuon]
use platform.nu [platform-errors platform-value-errors platform-spec platform-cells platform-rows]
use ini.nu [ini-apply]
use bench.nu [percentile samples-summary results-delta]
use usage.nu [words-misuse]
use ../toggles/toggle-monitor-scale.nu [mode-normalize monitor-logical-size position-relative positions-normalize monitors-merge]
use ../../configs/core/wallust/scripts/palette.nu [
    blend-floor condition-derived contrast-floors hex-rgb255 hex-to-rgb hsv-to-rgb hue-apart is-light mix palette-from-wal
    palette-load palette-rgb passes rgb-to-hex rgb-to-hsv
]
use ../../configs/base/apparmor/scripts/profile-flags.nu [profile-mode text-mode]
use ../../configs/base/bootvine/mod.nu [hooks-placed palette-cmdline]
use ../../configs/base/hardware/mod.nu [nvidia-driver-for]
use ../../configs/base/ssh/scripts/wake.nu [reach-blocker router-address]
use ../../configs/desktop/idle-guards/scripts/sleep-guard.nu [mic-recording]
use ../../configs/gaming/gamemode/mod.nu [gpu-section]
use ../../configs/core/locale/mod.nu [console-keymap]
use ../../configs/core/syncthing/scripts/pairing.nu [pairing-read]
use ../../configs/base/boot/remote-unlock/mod.nu [teardown-needed]
use ../../configs/base/boot/hardening/mod.nu [system harden-tokens]
use ../../configs/base/boot/scripts/boot.nu [key-of]
use ../../configs/core/herdr/mod.nu [TEXT_FLOORS theme-custom]

const SEED_DEFAULT = 20261204
const DRAW_HEX_END = 11
const UNIT_STEPS = 1000000
const THEMES = path self ../../themes
const TIME_MAX = 10sec

# --- generators: a draw is the case key hashed, so a case follows from the seed and its key alone ---

def draw [key: string, n: int]: nothing -> int {
    # the hot path of every generator: no assert call
    if $n < 1 { error make {msg: $"draw ($key): out of ($n)"} }
    # a leading 1: into int reads 0b, 0o and 0x as prefixes
    ("1" + ($key | hash md5 | str substring 0..$DRAW_HEX_END) | into int --radix 16) mod $n
}

def pick [key: string, from: list]: nothing -> any {
    if ($from | is-empty) { error make {msg: $"pick ($key): nothing to pick from"} }
    $from | get (draw $key ($from | length))
}

def coin [key: string]: nothing -> bool { (draw $key 2) == 0 }

def chance [key: string, one_in: int]: nothing -> bool {
    if $one_in < 2 { error make {msg: $"chance ($key): one in ($one_in) is no chance"} }
    (draw $key $one_in) == 0
}

def some [key: string, from: list]: nothing -> list { $from | enumerate | where {|e| coin $"($key)/($e.index)" } | get item }

def shuffled [key: string, from: list]: nothing -> list {
    $from | enumerate | sort-by {|e| draw $"($key)/($e.index)" $UNIT_STEPS } | get item
}

def unit [key: string]: nothing -> float { (draw $key ($UNIT_STEPS + 1)) / ($UNIT_STEPS | into float) }

def cases [default: int]: nothing -> int {
    let count = $env.PROPS_CASES? | default $default | into int
    if $count < 1 { error make {msg: $"PROPS_CASES=($count) checks nothing"} }
    $count
}

# What a check threw, null when it held. One that answers instead of asserting would pass whatever it found.
def problem-of [check: closure, case: any]: nothing -> any {
    try {
        let answer = do $check $case
        assert equal $answer null "the check answers instead of asserting"
        null
    } catch {|e| $"threw: ($e.rendered? | default $e.msg)" }
}

# Each failing case as one line naming the property and the case; check gets the case key and asserts.
def prop [name: string, count: int, check: closure]: nothing -> list<string> {
    assert ($count > 0) $"prop ($name): ($count) cases check nothing"
    let seed = $env.PROPS_SEED? | default $SEED_DEFAULT

    0..<$count | each {|i|
        let problem = problem-of $check $"($seed)/($name)/($i)"
        if $problem != null { $"($name) case ($i): ($problem)" }
    } | compact
}

# Seeds: fixed rows checked the same way, a failure naming the row.
def seeds [name: string, rows: list, check: closure]: nothing -> list<string> {
    assert ($rows | is-not-empty) $"seeds ($name): no rows, nothing is checked"

    $rows | enumerate | each {|r|
        let problem = problem-of $check $r.item
        if $problem != null { $"($name) seed ($r.index): ($problem)" }
    } | compact
}

def hex-byte [n: int]: nothing -> string {
    assert ($n in 0..255) $"hex-byte: ($n) is no byte"
    $n | format number | get upperhex | str substring 2.. | fill --alignment right --character "0" --width 2
}

def gen-hex [key: string]: nothing -> string {
    "#" + (0..2 | each {|i| hex-byte (draw $"($key)/($i)" 256) } | str join)
}

# --- state: text-render, file-lines, sqlite-snapshot ---

const RENDER_KEYS = [A B PORT]
# no literal ends in a key's letters before an @, so no token straddles a literal and a reference
const RENDER_LITERALS = ["-" " " "port " "$1" "${A}" "x" "\n" "@ "]
const RENDER_VALUES = ["x" "$1" 53 "a b" "" "${B}" "\\1"]
const LINE_POOL = ["a" "b c" "" "  " "\t" " x " "#"]

def render-check [key: string]: nothing -> nothing {
    let values = some $"($key)/v" $RENDER_KEYS
        | reduce --fold {} {|k, acc| $acc | insert $k (pick $"($key)/v/($k)" $RENDER_VALUES) }

    let parts = 0..<(draw $"($key)/n" 7) | each {|i|
        if (coin $"($key)/p/($i)") { return {ref: (pick $"($key)/r/($i)" ($RENDER_KEYS | append Z))} }
        {text: (pick $"($key)/t/($i)" $RENDER_LITERALS)}
    }

    let template = $parts | each {|p| if $p.ref? != null { $"@($p.ref)@" } else { $p.text } } | str join

    let want = $parts | each {|p|
        if $p.ref? == null { $p.text } else if $p.ref in $values { $values | get $p.ref | into string } else { $"@($p.ref)@" }
    } | str join

    let got = $template | text-render $values

    assert ($got == $want) $"($template | to nuon) with ($values | to nuon) gave ($got | to nuon), want ($want | to nuon)"
    assert (($template | text-render {}) == $template) $"($template | to nuon) changed without values"
}

def lines-check [work: path, key: string]: nothing -> nothing {
    let file = $work | path join $"lines-(draw $key $UNIT_STEPS)"
    let lines = 0..<(draw $"($key)/n" 7) | each {|i| pick $"($key)/l/($i)" $LINE_POOL }
    let text = ($lines | str join "\n") + (if (coin $"($key)/eol") { "\n" } else { "" })

    $text | save --force $file
    let want = $lines | where ($it | str trim) != ""
    assert ((file-lines $file) == $want) $"($text | to nuon) read as ((file-lines $file) | to nuon), want ($want | to nuon)"
}

def state-family [work: path]: nothing -> list<string> {
    assert ($RENDER_LITERALS | all { $in !~ '[A-Z]$' }) "text-render: a literal ends in a key's letters, a token could straddle it"

    let snapshot = seeds sqlite-snapshot [live.db] {|name|
        let db = $work | path join $name
        let copy = $work | path join saved copy.db

        ^sqlite3 $db "create table t (v text); insert into t values ('a');"
        # a .new left by a killed run: the backup goes into a fresh file, never into it
        mkdir ($copy | path dirname)
        "stale" | save --force $"($copy).new"
        sqlite-snapshot $db $copy
        let rows = ^sqlite3 $copy "select v from t" | str trim
        let first = open --raw $copy | hash sha256

        sqlite-snapshot $db $copy

        assert equal $rows "a" "the copy's rows"
        assert equal (open --raw $copy | hash sha256) $first "an unchanged database copies differently"
        assert not ($"($copy).new" | path exists) "the fresh file was not renamed over the copy"
    }

    [
        (prop text-render (cases 60) {|k| render-check $k })
        (prop file-lines (cases 30) {|k| lines-check $work $k })
        (seeds file-lines-missing [($work | path join missing)] {|f| assert ((file-lines $f) == []) "a missing file has lines" })
        $snapshot
    ] | flatten
}

# --- log: run-records over arbitrary bytes, bounded ---

const RECORD_LEVELS = [DEBUG INFO WARN ERROR]
# no newline among them: a garbage line stays one line; c3 28 is no utf-8
const GARBAGE_BYTES = [0x[00] 0x[ff] 0x[fe] 0x[7b] 0x[7d] 0x[22] 0x[5b] 0x[5d] 0x[20] 0x[31] 0x[c3 28] 0x[61] 0x[2c] 0x[3a]]
# valid json that is no record: run-records must skip each
const JSON_NO_RECORD = ["{}" "12" '"x"' "[]" '[{"level":"INFO","msg":"x"}]' '{"level":"INFO"}' '{"msg":"x"}' "null"]

def record-line [key: string, msg: string]: nothing -> string {
    assert ("\n" not-in $msg) $"record-line ($key): ($msg | to nuon) would span lines"
    {time: t, level: (pick $"($key)/level" $RECORD_LEVELS), run: r, module: (pick $"($key)/module" ["" m]), msg: $msg} | to json --raw
}

def records-check [file: path, key: string]: nothing -> nothing {
    let chunks = 0..<(draw $"($key)/n" 9) | each {|i|
        let k = $"($key)/c/($i)"

        match (draw $"($k)/kind" 5) {
            0 | 1 => {bytes: (record-line $k $"m($i)" | into binary), msg: $"m($i)"}
            2 => {bytes: (0..(draw $"($k)/len" 8) | each {|j| pick $"($k)/b/($j)" $GARBAGE_BYTES } | bytes collect), msg: null}
            3 => {bytes: (pick $"($k)/json" $JSON_NO_RECORD | into binary), msg: null}
            _ => {bytes: ("" | into binary), msg: null}
        }
    }

    # the last line may be cut off: a prefix of a record, never itself json
    let tail = if (coin $"($key)/cut") { record-line $"($key)/cut" cut | str substring 0..(draw $"($key)/at" 40) | into binary } else { 0x[] }
    let bytes = $chunks | each {|c| $c.bytes | bytes add --end 0x[0a] } | append $tail | bytes collect

    $bytes | save --force --raw $file
    let got = with-env {DOT_LOG: ERROR} { run-records $file }
    let want = $chunks | where msg != null | get msg

    assert ($got | all {|r| ($r | describe | str starts-with record) }) $"a non-record came back: ($got | to nuon)"
    assert (($got | get --optional msg) == $want) $"($bytes | to nuon) read as ($got | to nuon), want messages ($want | to nuon)"
}

def log-family [work: path]: nothing -> list<string> {
    let file = $work | path join run.jsonl
    let run = {|timeout: duration, seconds: string| with-env {TMPDIR: $work} { bounded $timeout { ^sleep $seconds | complete | get exit_code } } }

    [
        (prop run-records (cases 60) {|k| records-check $file $k })
        (seeds run-records-bom [0x[ff fe] 0x[fe ff]] {|mark|
            $mark | bytes add --end ($"\n(record-line bom first)\n" | into binary) | save --force --raw $file
            assert ((with-env {DOT_LOG: ERROR} { run-records $file } | get --optional msg) == [first]) (
                $"a file opening with ($mark | to nuon) lost its records"
            )
        })
        (seeds run-records-pruned [($work | path join gone.jsonl)] {|f| assert ((run-records $f) == []) "a pruned file has records" })
        (seeds bounded [[1min "0" {value: 0, timed_out: false}] [200ms "30" {value: null, timed_out: true}]] {|c|
            assert ((do $run $c.0 $c.1) == $c.2) $"a body of ($c.1)s in ($c.0) is not ($c.2 | to nuon)"
        })
        (seeds bounded-clean [($work | path join "dot-bound-*")] {|left| assert equal (glob $left) [] "bounded left its marker dir" })
    ] | flatten
}

# --- options: options-nuon-set, option-value-errors, options-resolve ---

const NUON_KEYS = [label groups facts enable "base/fail2ban" "core/locale" lang offload]
const NUON_SCALARS = ["box" "A box" "true" "" "de_DE.UTF-8" "wireguard/box.conf" 60 0 true false null 1.5]
const NUON_COMMENT = "# note"
const NUON_DEPTH_MAX = 2

def gen-value [key: string, depth: int]: nothing -> any {
    assert ($depth <= $NUON_DEPTH_MAX) $"gen-value ($key): ($depth) records deep"

    match (draw $"($key)/kind" (if $depth < $NUON_DEPTH_MAX { 5 } else { 4 })) {
        0 | 1 | 2 => (pick $"($key)/s" $NUON_SCALARS)
        3 => (0..<(draw $"($key)/n" 4) | each {|i| pick $"($key)/l/($i)" ["base" "core" "a b" 1 "x"] })
        _ => (gen-record $key ($depth + 1))
    }
}

def gen-record [key: string, depth: int]: nothing -> record {
    some $"($key)/keys" $NUON_KEYS | reduce --fold {} {|k, acc| $acc | insert $k (gen-value $"($key)/($k)" $depth) }
}

def nuon-key [key: string]: nothing -> string {
    if $key =~ '^[A-Za-z_][A-Za-z0-9_-]*$' and $key not-in ["true" "false" "null"] { $key } else { $key | to nuon }
}

# A file's text as the settings window writes it, some entries with a comment above, some records on one line.
def gen-nuon-text [key: string, record: record]: nothing -> record {
    let chunks = $record | items {|k, v|
        let comment = if (coin $"($key)/comment/($k)") { $"    ($NUON_COMMENT) ($k)\n" } else { "" }
        let inline = ($v | describe | str starts-with record) and (coin $"($key)/inline/($k)")
        let text = if $inline { $v | options-to-nuon --inline } else { $v | options-to-nuon --indent 1 }
        {key: $k, text: $"($comment)    (nuon-key $k): ($text)\n"}
    }

    let text = "{\n" + ($chunks | get text | str join) + "}\n"
    assert equal ($text | from nuon) $record $"gen-nuon-text ($key): the text is another record"
    {text: $text, chunks: $chunks}
}

# The record with cell set, or dropped with remove; a record left empty on the cell's path goes too.
def ref-set [cell: list<string>, value: any, remove: bool]: record -> record {
    let record = $in
    assert ($cell | is-not-empty) "ref-set: no key to set"
    let key = $cell.0

    if ($cell | length) == 1 { return (if $remove { $record | reject --optional $key } else { $record | upsert $key $value }) }
    let below = $record | get --optional $key
    if $remove and not ($below | describe | str starts-with record) { return $record }
    let inner = $below | default {} | ref-set ($cell | skip 1) $value $remove
    if ($inner | is-empty) { $record | reject --optional $key } else { $record | upsert $key $inner }
}

# A cell into the record: through existing records, ending on a leaf, a record or a new key.
def gen-cell [key: string, record: record]: nothing -> list<string> {
    mut cell = []
    mut here = $record

    for depth in 0..2 {
        let known = $here | columns
        let from_known = ($known | is-not-empty) and not (chance $"($key)/new/($depth)" 3)
        let k = if $from_known { pick $"($key)/k/($depth)" $known } else { pick $"($key)/n/($depth)" $NUON_KEYS }

        $cell = $cell | append $k
        let below = $here | get --optional $k
        let absent = $k not-in $known
        let enterable = $below == null or ($below | describe | str starts-with record)
        let into = if $absent { chance $"($key)/deeper/($depth)" 4 } else { $enterable and (coin $"($key)/down/($depth)") }

        if not $into { break }
        $here = $below | default {}
    }

    assert ($cell | is-not-empty) $"gen-cell ($key): names no key"
    $cell
}

def records-on-path-empty [record: record, cell: list<string>]: nothing -> bool {
    $cell | drop | reduce --fold {here: $record, empty: false} {|k, acc|
        let below = $acc.here | get --optional $k
        if not ($below | describe | str starts-with record) { return {here: {}, empty: $acc.empty} }
        {here: $below, empty: ($acc.empty or ($below | is-empty))}
    } | get empty
}

def nuon-set-check [key: string]: nothing -> nothing {
    let record = gen-record $"($key)/r" 0
    let file = gen-nuon-text $key $record
    let cell = gen-cell $"($key)/cell" $record
    let current = try { $record | get ($cell | into cell-path) } catch { null }
    let existing = $current != null and not ($current | describe | str starts-with record)
    let remove = chance $"($key)/remove" 4
    let same = $existing and not $remove and (coin $"($key)/same")
    let value = if $same { $current } else { gen-value $"($key)/value" 1 }
    let out = $file.text | options-nuon-set $cell $value --remove=$remove
    let want = $record | ref-set $cell $value $remove
    let input = $"($file.text | to nuon) at ($cell | to nuon) set ($value | to nuon) remove ($remove)"
    let comments = {|text| $text | lines | where ($it | str trim | str starts-with $NUON_COMMENT) | length }
    let missing = $remove and $current == null and (try { $record | get ($cell | into cell-path); false } catch { true })

    assert (($out | from nuon) == $want) $"($input) reads back as ($out | from nuon | to nuon), want ($want | to nuon)"
    assert (($out | options-nuon-set $cell $value --remove=$remove) == $out) $"($input): a second set changes ($out | to nuon)"
    assert ($file.chunks | where key != $cell.0 | all {|c| $out | str contains $c.text }) $"($input): another entry moved in ($out | to nuon)"
    assert ((do $comments $out) == (do $comments $file.text)) $"($input): a comment went in ($out | to nuon)"
    assert (not $same or $out == $file.text) $"($input): the same value changed the bytes to ($out | to nuon)"
    assert (not $missing or (records-on-path-empty $record $cell) or $out == $file.text) $"($input): removing a missing key changed ($out | to nuon)"
}

const NUON_FILE = '{
    hostname: box
    label: "A box"
    groups: [base core]
    facts: {
        # the lab tunnel
        wireguard: wireguard/box.conf
        homelab: true
    }
    "base/fail2ban": {enable: false}
}
'

# the last fact's line, a new one follows it
const NUON_FACT = "        homelab: true\n"

# The exact texts the settings window relies on: quoting kept, a one-line record stays on its line, a whole rewrite.
def nuon-set-seeds []: nothing -> list<string> {
    assert ($NUON_FILE | str contains $NUON_FACT) "nuon-set-seeds: the file lacks the fact its rows add after"
    let locale_added = $NUON_FILE | str replace "}\n}\n" "}\n    \"core/locale\": {\n        lang: de_DE.UTF-8\n    }\n}\n"

    let rows = [
        [text cell value remove want];
        [$NUON_FILE [label] "A box" false $NUON_FILE]
        [$NUON_FILE [label] "B box" false ($NUON_FILE | str replace '"A box"' '"B box"')]
        [$NUON_FILE [groups] [base] false ($NUON_FILE | str replace "[base core]" "[base]")]
        [$NUON_FILE [facts homelab] false false ($NUON_FILE | str replace "homelab: true" "homelab: false")]
        [$NUON_FILE [facts offload] target false ($NUON_FILE | str replace $NUON_FACT $"($NUON_FACT)        offload: target\n")]
        [$NUON_FILE [packages_keep] [a] false ($NUON_FILE | str replace "}\n}\n" "}\n    packages_keep: [a]\n}\n")]
        [$NUON_FILE [label] null false ($NUON_FILE | str replace '"A box"' "null")]
        [$NUON_FILE [facts wireguard_peer] null false ($NUON_FILE | str replace $NUON_FACT $"($NUON_FACT)        wireguard_peer: null\n")]
        [$NUON_FILE [label] null true ($NUON_FILE | str replace "    label: \"A box\"\n" "")]
        [$NUON_FILE [nix_keep] null true $NUON_FILE]
        [$NUON_FILE ["core/locale" lang] null true $NUON_FILE]
        [$NUON_FILE ["base/fail2ban" enable] true false ($NUON_FILE | str replace "{enable: false}" "{enable: true}")]
        [$NUON_FILE ["base/fail2ban" bantime] 60 false ($NUON_FILE | str replace "{enable: false}" "{enable: false, bantime: 60}")]
        [$NUON_FILE ["base/fail2ban" enable] null true ($NUON_FILE | str replace "    \"base/fail2ban\": {enable: false}\n" "")]
        [$NUON_FILE ["core/locale" lang] "de_DE.UTF-8" false $locale_added]
        [$NUON_FILE [facts wireguard] "wireguard/other.conf" false ($NUON_FILE | str replace "wireguard/box.conf" '"wireguard/other.conf"')]
        ["" [x] 1 false "{\n    x: 1\n}\n"]
        ["{a: 1}\n" [b] 2 false "{\n    a: 1\n    b: 2\n}\n"]
        ["{\n    a: null # kept\n    b: 1 # kept\n}\n" [a x] 2 false "{\n    a: {\n        x: 2\n    } # kept\n    b: 1 # kept\n}\n"]
    ]

    let exact = seeds options-nuon-set $rows {|c|
        let got = $c.text | options-nuon-set $c.cell $c.value --remove=$c.remove
        assert ($got == $c.want) $"($c.cell | to nuon) gave ($got | to nuon)"
    }

    let brace = seeds options-nuon-set-brace ["{\n    a: 1}\n"] {|text|
        assert equal ($text | options-nuon-set [b] 2 | from nuon) {a: 1, b: 2} "a brace after an entry"
    }

    let emptied = seeds options-nuon-set-emptied [$NUON_FILE] {|text|
        let out = $text | options-nuon-set [facts wireguard] null --remove | options-nuon-set [facts homelab] null --remove
        assert equal ($out | from nuon | get --optional facts) null $"facts emptied by two removes stays: ($out)"
    }

    $exact ++ $brace ++ $emptied
}

const SPEC_TYPES = [string "string?" path "path?" "list<string>" int float bool]
const SPEC_PATTERNS = ['^https?://' '^[a-z]+$']
const SPEC_VALUES = [null "a" "media" "https://a.org" "A b" "a\nb" '~/dl" --exec x "' [] [media] [media x] 3 7 0.5 NaN true]
# most cases draw a value of the spec's own type, so choices, patterns and bounds are reached
const SPEC_TYPED_VALUES = {
    string: [a media "https://a.org" "A b" mic "a\tb"]
    "string?": [null a media "https://a.org" "A b" "[Settings]\nx"]
    path: ["~/downloads" "/a b/c" '~/dl" --exec x "' 'C:\dl' "a\nb"]
    "path?": [null "~/downloads" 'a"b' 'a\']
    "list<string>": [[] [media] [media x] [mic ssh] [x] [a "b\nc"]]
    int: [1 2 3 5 7]
    float: [0.5 -2.5 3 NaN inf -inf]
    bool: [true false]
}

# What option-value-errors answers, from its documented rules: type, then choices, then pattern, then the bounds.
def value-errors-model [spec: record, value: any]: nothing -> list<string> {
    assert ($spec.type in $SPEC_TYPES) $"value-errors-model: no rule for ($spec.type)"
    let where = "f: m.k"
    let type = $value | describe
    let nullable = $spec.type | str ends-with "?"
    let base = $spec.type | str trim --right --char "?"

    let typed = match $base {
        "list<string>" => ($type in ["list<string>" "list<any>"])
        "float" => ($type in [float int])
        "path" => ($type == string or ($nullable and $value == null))
        _ => ($type == $base or ($nullable and $value == null))
    }

    if not $typed { return [$"($where): ($value | to nuon) is ($type), wants ($spec.type)"] }
    let scalars = if $type == "list<string>" { $value } else { [$value] }
    if $type == float and ($value in [inf -inf] or $value != $value) { return [$"($where): ($value | to nuon) is no finite number"] }

    let control = {|c| ($c | into binary | first) in 0..31 or $c == (char --integer 127) }
    if ($scalars | any {|v| ($v | describe) == string and ($v | split chars | any $control) }) {
        return [$"($where): ($value | to json --raw) holds a newline or other control character"]
    }
    if $base == path and $type == string and ($value | split chars | any { $in in ['"' '\'] }) {
        return [$"($where): ($value | to json --raw) holds a quote or backslash, which no path may"]
    }
    let choices = $spec.choices? | default []
    let listed = ($spec.type | str starts-with "list<") and $value != null
    let outside = if $listed { $value } else { [$value] } | where $it != null and $it not-in $choices

    if ($choices | is-not-empty) and ($outside | is-not-empty) {
        return [$"($where): (if $listed { $outside } else { $value } | to nuon) is not one of ($choices | to nuon)"]
    }

    if $type == string and $spec.pattern? != null and not ($value =~ $spec.pattern) {
        let wanted = if ($spec.doc? | is-empty) { "" } else { $", wanted: ($spec.doc)" }
        return [$"($where): ($value | to nuon) does not match ($spec.pattern)($wanted)"]
    }
    let low = if $value != null and $spec.min? != null and $value < $spec.min { [$"($where): ($value) is below ($spec.min)"] } else { [] }
    let high = if $value != null and $spec.max? != null and $value > $spec.max { [$"($where): ($value) is above ($spec.max)"] } else { [] }

    $low ++ $high
}

def value-errors-check [key: string]: nothing -> nothing {
    let type = pick $"($key)/type" $SPEC_TYPES

    let spec = {type: $type}
        | if (coin $"($key)/choices") { insert choices (some $"($key)/c" [media mic ssh a]) } else { $in }
        | if ($type | str starts-with string) and (chance $"($key)/pattern" 3) { insert pattern (pick $"($key)/p" $SPEC_PATTERNS) } else { $in }
        | if $type in [int float] and (coin $"($key)/bounds") { insert min 2 | insert max 5 } else { $in }

    let value = pick $"($key)/value" (if (chance $"($key)/foreign" 3) { $SPEC_VALUES } else { $SPEC_TYPED_VALUES | get $type })
    let got = option-value-errors m k $spec $value f
    let want = value-errors-model $spec $value

    assert ($got == $want) $"($spec | to nuon) on ($value | to nuon) gave ($got | to nuon), want ($want | to nuon)"
}

# A path option's values as dot set takes them: one with a quote or backslash ends the quotes a config file holds it in.
def value-errors-seeds []: nothing -> list<string> {
    let rows = [
        [type value refused];
        [path '~/dl" --exec x "' true]
        ["path?" 'C:\dl' true]
        [path "~/dl:x" false]
        [path "/a b/it's" false]
        [string 'say "hi"' false]
    ]

    seeds option-value-errors $rows {|c|
        let got = option-value-errors m k {type: $c.type} $c.value f
        let input = $"($c.type) ($c.value | to nuon)"
        assert equal $got (value-errors-model {type: $c.type} $c.value) $"($input): against the model"
        assert equal ($got | is-not-empty) $c.refused $"($input): refused, with ($got | to nuon)"
    }
}

# options-resolve's enable layering: a layer turns a module off; one turning it on over an off below is noted, not obeyed.
def resolve-check [key: string]: nothing -> nothing {
    let layer = {|k| [null true false] | get (draw $k 3) }
    let modules = 0..(draw $"($key)/n" 3) | each {|i| {id: $"g/m($i)", options: {}, selected: (coin $"($key)/sel/($i)"), native: []} }
    let platform = $modules | each {|m| {id: $m.id, on: (do $layer $"($key)/p/($m.id)")} }
    let profile_on = coin $"($key)/profile"
    let profile = $modules | each {|m| {id: $m.id, on: (if $profile_on { do $layer $"($key)/u/($m.id)" })} }
    let stray = chance $"($key)/stray" 4
    let options_of = {|rows| $rows | where on != null | reduce --fold {} {|r, acc| $acc | insert $r.id {enable: $r.on} } }
    let platform_options = do $options_of $platform | if $stray { insert "g/gone" {enable: true} } else { $in }
    let profile_layer = if $profile_on { {options_file: u, options: (do $options_of $profile)} }
    let got = options-resolve $modules {options_file: p, options: $platform_options} $profile_layer

    let model = $modules | each {|m|
        let p = $platform | where id == $m.id | first | get on
        let u = $profile | where id == $m.id | first | get on
        let p_error = $p == true and not $m.selected
        let after_platform = if $p == null or $p_error { $m.selected } else { $p }
        let u_error = $u == true and not $after_platform
        let value = if $u == null or $u_error { $after_platform } else { $u }

        let note = {|layer: string, reset: string|
            $"($layer): ($m.id).enable is true, but the machine leaves ($m.id) off and that wins; drop it with: dot set ($reset) ($m.id).enable"
        }
        let notes = [(if $p_error { do $note p "--machine --default" }) (if $u_error { do $note u "--default" })] | compact

        {id: $m.id, value: $value, notes: $notes}
    }

    let want_errors = if $stray { ["p: g/gone is no module"] } else { [] }
    let want_notes = $model | get notes | flatten
    let values = $got.rows | each {|r| {id: $r.id, value: $r.values.enable} }
    let input = $"modules ($modules | select id selected | to nuon), platform ($platform_options | to nuon), profile ($profile | to nuon)"

    assert ($got.errors == $want_errors) $"($input): errors ($got.errors | to nuon), want ($want_errors | to nuon)"
    assert ($got.notes == $want_notes) $"($input): notes ($got.notes | to nuon), want ($want_notes | to nuon)"
    assert ($values == ($model | select id value)) $"($input): enable ($values | to nuon), want ($model | select id value | to nuon)"
}

# option-value-parse reads a value back from the text dot set takes for it: a string as typed, the rest as nuon.
def value-parse-check [key: string]: nothing -> nothing {
    let type = pick $"($key)/type" $SPEC_TYPES
    let value = pick $"($key)/value" ($SPEC_TYPED_VALUES | get $type)
    let text = if ($value | describe) == string { $value } else { $value | to nuon }
    let got = option-value-parse {type: $type} $text
    let want = if $type == float and ($value | describe) == int { $value | into float } else { $value }
    # NaN equals nothing, itself included
    let same = $got == $want or (($want | describe) == float and $want != $want and $got != $got)

    assert $same $"($type) from ($text | to nuon) gave ($got | to nuon), want ($want | to nuon)"
    assert equal ($got | describe) ($want | describe) $"the type of ($type) from ($text | to nuon)"
}

# The texts a shell hands dot set as typed: a negative, a strftime string nuon reads as no string, a quoted one.
def value-parse-seeds []: nothing -> list<string> {
    let rows = [
        [type text want];
        [int "-1" -1]
        [int "+007" 7]
        [float "2" 2.0]
        [float "-.5" -0.5]
        [float "-inf" -inf]
        [string "%H:%M:%S x" "%H:%M:%S x"]
        [string "1.50" "1.50"]
        [string "true" "true"]
        [string '"quoted"' quoted]
        # the settings window's JSON.stringify escape, which nuon does not read
        [string '"a\u0001b"' "a\u{1}b"]
        ["string?" "null" null]
        [bool "false" false]
        ["list<string>" "[a b]" [a b]]
    ]

    let exact = seeds option-value-parse $rows {|c|
        let got = option-value-parse {type: $c.type} $c.text
        assert equal $got $c.want $"($c.type) from ($c.text)"
        assert equal ($got | describe) ($c.want | describe) $"the type of ($c.type) from ($c.text)"
    }

    $exact ++ (seeds option-value-parse-oversized ["99999999999999999999"] {|text|
        let refused = try { option-value-parse {type: int} $text; "parsed" } catch {|e| $e.msg }
        assert ($refused | str contains "64-bit") $"an int past 64 bits: ($refused)"
    })
}

def options-family []: nothing -> list<string> {
    [
        (prop options-nuon-set (cases 60) {|k| nuon-set-check $k })
        (nuon-set-seeds)
        (prop option-value-errors (cases 80) {|k| value-errors-check $k })
        (value-errors-seeds)
        (prop option-value-parse (cases 40) {|k| value-parse-check $k })
        (value-parse-seeds)
        (prop options-resolve (cases 40) {|k| resolve-check $k })
    ] | flatten
}

# --- platform: platform-errors against the spec it validates by ---

const PLATFORM_GROUPS = [base core programming]
const PLATFORM_GROUP_MODULE = "programming/docker"

def platform-repo [work: path]: nothing -> path {
    let repo = $work | path join platform-repo
    assert not ($repo | path exists) $"platform-repo: ($repo) is there already, its groups would join these"
    $PLATFORM_GROUPS | append secrets | each {|g| mkdir ($repo | path join configs $g) }
    mkdir ($repo | path join configs $PLATFORM_GROUP_MODULE)
    "" | save --force ($repo | path join configs $PLATFORM_GROUP_MODULE mod.nu)

    $repo
}

# A value the spec at cell accepts, drawn from its type, choices and pattern.
def platform-valid [key: string, cell: list<string>]: nothing -> any {
    let spec = platform-spec $cell
    assert ($spec != null) $"platform-valid: ($cell | to nuon) is no key"
    let nullable = $spec.type | str ends-with "?"

    if $nullable and (chance $"($key)/null" 3) { return null }
    if $cell == [groups] { return (some $"($key)/g" ($PLATFORM_GROUPS | append $PLATFORM_GROUP_MODULE) | default --empty [base]) }
    if ($spec.choices? | is-not-empty) { return (pick $"($key)/c" $spec.choices) }
    if $spec.pattern? != null { return "2026-11-01" }

    match ($spec.type | str trim --right --char "?") {
        "bool" => (coin $"($key)/b")
        "list<string>" => (some $"($key)/l" [it87-dkms-git a b])
        _ => (pick $"($key)/s" [box "A box" "wireguard/box.conf"])
    }
}

# A value the spec at cell refuses with exactly one line.
def platform-invalid [key: string, cell: list<string>]: nothing -> any {
    let spec = platform-spec $cell
    assert ($spec != null) $"platform-invalid: ($cell | to nuon) is no key"
    let wrong = [(if $spec.type == bool { "yes" } else { 3 })]

    let refused = if $cell == [groups] { [[nope] [] [secrets] ["a b"]] } else if ($spec.choices? | is-not-empty) { [tablet] } else if (
        $spec.pattern? != null
    ) { [latest] } else if ($spec.type | str starts-with list) { [["a b"] [1]] } else { [] }

    pick $key ($wrong ++ $refused)
}

def platform-check [repo: path, key: string]: nothing -> nothing {
    let cells = platform-cells | where {|c| (platform-spec $c).fixed == false or (coin $"($key)/fixed") }
    let chosen = some $"($key)/cells" $cells
    let broken = some $"($key)/broken" $chosen | first (draw $"($key)/nbroken" 3)

    let raw = $chosen | reduce --fold {} {|cell, acc|
        let k = $"($key)/($cell | str join '.')"
        let value = if $cell in $broken { platform-invalid $k $cell } else { platform-valid $k $cell }
        if ($cell | length) == 1 { return ($acc | insert $cell.0 $value) }
        $acc | upsert $cell.0 {|r| $r | get --optional $cell.0 | default {} | insert $cell.1 $value }
    }

    let stray = match (draw $"($key)/stray" 6) { 0 => [colour], 1 => [facts colour], 2 => [facts], _ => null }
    let raw = match $stray { null => $raw, [facts] => ($raw | upsert facts [homelab]), _ => ($raw | upsert ($stray | into cell-path) red) }
    let got = platform-errors $repo $raw f.nuon
    let want = if $stray != null { 1 } else { $broken | length }

    assert (($got | length) == $want) $"($raw | to nuon) gave ($got | to nuon), want ($want) errors for ($broken | to nuon)"
    assert ($got | all { str starts-with "f.nuon: " }) $"($raw | to nuon): a line without its file: ($got | to nuon)"
}

# The spec's keys as the settings window lists them, and its rows of a file.
def platform-shape-check [repo: path]: nothing -> nothing {
    let cells = platform-cells
    let file = $repo | path join box.nuon

    {hostname: box, groups: [core $PLATFORM_GROUP_MODULE], facts: {homelab: true}} | save --force $file
    let rows = with-env {FORM_FACTOR: laptop} { platform-rows $repo {file: $file} }
    let row = {|key| $rows | where key == $key | first }
    let named = platform-value-errors $repo [facts offload] server "dot set" | first

    assert ((platform-spec [hostname]).fixed) "hostname is not fixed"
    assert equal (platform-spec [facts homelab]).group facts "a fact's group"
    assert equal (platform-spec [facts homelab]).apply apply "a fact does not wait for dot apply"
    assert ((platform-spec [extra_packages]).apply == packages) "packages do not wait for dot apply --packages"
    assert ([[facts] [nope] [facts nope] [label x]] | all {|c| (platform-spec $c) == null }) "a non-key has a spec"
    assert ([facts homelab] in $cells) "a fact is not listed as a key"
    assert ([facts] not-in $cells) "the facts record is listed as a key"
    assert ($cells | all {|c| (platform-spec $c).apply in [live apply packages] }) "a key's apply is none dot set knows"
    assert ($named | str contains "platform.facts.offload") $"the target is not named: ($named)"
    assert (($rows | length) == ($cells | length)) "not one row per key"
    assert (((do $row groups) | select value source) == {value: [core $PLATFORM_GROUP_MODULE], source: platform}) "groups not as set"
    assert ((do $row groups).choices == ($PLATFORM_GROUPS | append $PLATFORM_GROUP_MODULE)) (
        "groups choose among other than the groups and set modules"
    )
    assert equal (do $row groups).default $PLATFORM_GROUPS "unset groups are not all of them"
    assert (do $row groups).nonempty "groups may go empty"
    assert (((do $row form_factor) | select value source) == {value: laptop, source: default}) "form factor does not fall back"
    assert (((do $row facts.homelab) | select value source) == {value: true, source: platform}) "a set fact not as set"
    assert (((do $row facts.offload) | select value source) == {value: null, source: default}) "an unset fact not as default"
}

def platform-family [work: path]: nothing -> list<string> {
    let repo = platform-repo $work
    (prop platform-errors (cases 60) {|k| platform-check $repo $k }) ++ (seeds platform-shape [$repo] {|r| platform-shape-check $r })
}

# --- ini-apply against a reference parser ---

const INI_SECTIONS = ["" a b c]
const INI_KEYS = [k j x]
const INI_VALUES = ["1" "2" "x" "a b" ""]
const INI_LIB = path self ini.nu

# Each key's value as {section, key, value} rows, sorted; a key's first line wins.
def ini-parse [text: string]: nothing -> table {
    $text | lines | reduce --fold {section: "", rows: []} {|line, acc|
        let header = $line | str trim | parse --regex '^\[(?<s>.*)\]$' | get --optional 0.s
        if $header != null { return ($acc | update section $header) }
        if ($line =~ '^\s*[#;]') or not ($line | str contains "=") { return $acc }
        let key = $line | split row "=" | first | str trim
        let value = $line | split row --number 2 "=" | last | str trim

        if ($acc.rows | any {|r| $r.section == $acc.section and $r.key == $key }) { return $acc }

        $acc | update rows { append {section: $acc.section, key: $key, value: $value} }
    } | get rows | sort-by section key
}

# Each key line as {section, key}, in the text's order.
def ini-key-lines [text: string]: nothing -> table {
    $text | lines | reduce --fold {section: "", rows: []} {|line, acc|
        let header = $line | str trim | parse --regex '^\[(?<s>.*)\]$' | get --optional 0.s
        if $header != null { return ($acc | update section $header) }
        if ($line =~ '^\s*[#;]') or not ($line | str contains "=") { return $acc }
        $acc | update rows { append {section: $acc.section, key: ($line | split row "=" | first | str trim)} }
    } | get rows
}

# Each section's keys in the order of their lines.
def ini-order []: table -> table {
    group-by --to-table section | each {|g| {section: $g.section, keys: $g.items.key} } | sort-by section
}

def gen-ini [key: string]: nothing -> string {
    let text = some $"($key)/s" $INI_SECTIONS | each {|s|
        let header = if $s == "" { [] } else { [$"[($s)]"] }

        let entries = some $"($key)/($s)/k" $INI_KEYS | each {|k|
            let v = pick $"($key)/($s)/($k)" $INI_VALUES
            if (coin $"($key)/($s)/($k)/spaced") { $" ($k) = ($v)" } else { $"($k)=($v)" }
        }

        let comment = if (chance $"($key)/($s)/comment" 3) { ["# a comment"] } else { [] }
        let blank = if (chance $"($key)/($s)/blank" 3) { [""] } else { [] }

        $header ++ $comment ++ $entries ++ $blank
    } | flatten | each { $"($in)\n" } | str join

    let entries = $text | lines | where ($it | str contains "=") | length
    assert equal (ini-parse $text | length) $entries $"gen-ini ($key): the reference parser misses an entry of ($text | to nuon)"
    $text
}

def subsequence [inner: list, outer: list]: nothing -> bool {
    $outer | reduce --fold $inner {|line, left|
        if ($left | is-not-empty) and $left.0 == $line { $left | skip 1 } else { $left }
    } | is-empty
}

def ini-check [key: string]: nothing -> nothing {
    let text = gen-ini $"($key)/t"

    let values = some $"($key)/vs" ($INI_SECTIONS | append d) | reduce --fold {} {|s, acc|
        let entries = some $"($key)/vk/($s)" $INI_KEYS
            | reduce --fold {} {|k, r| $r | insert $k (pick $"($key)/vv/($s)/($k)" ($INI_VALUES | append 7)) }
        $acc | insert $s $entries
    }

    let missing_only = coin $"($key)/missing"
    let out = $text | ini-apply $values $missing_only
    let sets = $values | items {|section, keys|
        $keys | items {|key, value| {section: $section, key: $key, value: ($value | into string)} }
    } | flatten

    let want = $sets | reduce --fold (ini-parse $text) {|set, rows|
        let known = $rows | any {|r| $r.section == $set.section and $r.key == $set.key }
        if $known and $missing_only { $rows } else { $rows | where {|r| $r.section != $set.section or $r.key != $set.key } | append $set }
    } | sort-by section key

    # a section's keys keep their places, a new key goes after them, each in the order given
    let want_order = $sets | reduce --fold (ini-key-lines $text) {|set, order|
        if ($order | any {|o| $o.section == $set.section and $o.key == $set.key }) { return $order }
        $order | append {section: $set.section, key: $set.key}
    } | ini-order

    let input = $"($text | to nuon) with ($values | to nuon) missing_only ($missing_only)"
    let comments = {|t| $t | lines | where ($it | str starts-with "#") }

    assert ((ini-parse $out) == $want) $"($input) gave ($out | to nuon), reads ((ini-parse $out) | to nuon), want ($want | to nuon)"
    assert (($out | ini-apply $values $missing_only) == $out) $"($input): a second apply changes ($out | to nuon)"
    assert ((do $comments $out) == (do $comments $text)) $"($input): a comment went in ($out | to nuon)"
    assert (not $missing_only or (subsequence ($text | lines) ($out | lines))) $"($input): missing_only changed a line: ($out | to nuon)"
    assert ((ini-key-lines $out | ini-order) == $want_order) (
        $"($input): keys in the order ((ini-key-lines $out | ini-order) | to nuon), want ($want_order | to nuon)"
    )
}

def ini-family [work: path]: nothing -> list<string> {
    let exact = seeds ini-apply [
        ["[a]\nk=1\n" {a: {k: 2}} false "[a]\nk=2\n"]
        ["[a]\nk=1\n[b]\n" {a: {j: x}} false "[a]\nk=1\nj=x\n[b]\n"]
        ["[a]\nk=1\n" {b: {k: 1}} false "[a]\nk=1\n\n[b]\nk=1\n"]
        ["k=1\n[a]\n" {"": {k: 2}} false "k=2\n[a]\n"]
        ["[a]\nk=1\n" {a: {k: 2, j: 3}} true "[a]\nk=1\nj=3\n"]
        ["" {a: {k: 1}} false "[a]\nk=1\n"]
    ] {|c| assert (($c.0 | ini-apply $c.1 $c.2) == $c.3) $"($c.0 | to nuon) gave ($c.0 | ini-apply $c.1 $c.2 | to nuon)" }

    # nu declares a file's defs before it parses that file's imports, so a module's update verb shadows the builtin there
    let dir = $work | path join ini-module
    mkdir $dir

    [
        $"use ($INI_LIB) [ini-apply]"
        "export def update [cfg: record] { }"
        'export def link [cfg: record] { "[a]\nk=1\n" | ini-apply {a: {k: 2}} false }'
    ] | each { $"($in)\n" } | str join | save --force ($dir | path join mod.nu)

    let shadow = seeds ini-apply-shadowed [($dir | path join mod.nu)] {|module|
        let run = ^$nu.current-exe --no-config-file -c $"use ($module) [link]; link {} | to nuon" | complete
        assert equal $run.exit_code 0 $"ini-apply under a module with an update verb: ($run.stderr)"
        assert equal ($run.stdout | str trim) ("[a]\nk=2\n" | to nuon) "ini-apply under a module with an update verb"
    }

    (prop ini-apply (cases 60) {|k| ini-check $k }) ++ $exact ++ $shadow
}

# --- bench statistics ---

def bench-check [key: string]: nothing -> nothing {
    let whole = coin $"($key)/whole"
    let samples = 0..(draw $"($key)/n" 30) | each {|i|
        if $whole { (draw $"($key)/s/($i)" 50) * 1.0 } else { (draw $"($key)/s/($i)" 500) / 10.0 }
    }
    let sorted = $samples | sort
    let n = $samples | length
    let p = unit $"($key)/p"
    let q = unit $"($key)/q"
    let rank = [($p * $n | math ceil) 1] | math max
    # whole samples put the budget on the p95 itself half the time
    let budget = [1 (if $whole and (coin $"($key)/at") { $samples | percentile 0.95 | into int } else { draw $"($key)/budget" 50 })] | math max
    let summary = $samples | samples-summary $budget
    let names = [a b c]

    let earlier = 0..<(draw $"($key)/e" 5) | each {|i|
        {
            name: (pick $"($key)/en/($i)" $names)
            median_ms: ((draw $"($key)/em/($i)" 3) * 10.0), p95_ms: ((draw $"($key)/ep/($i)" 3) * 20.0)
        }
    }

    let now = some $"($key)/now" $names | each {|name|
        {name: $name, median_ms: ((draw $"($key)/nm/($name)" 100) + 1.0), p95_ms: ((draw $"($key)/np/($name)" 100) + 1.0)}
    }

    let want_delta = $now | each {|r|
        let before = $earlier | where name == $r.name | get --optional 0
        if $before == null or $before.median_ms == 0 or $before.p95_ms == 0 { {name: $r.name, median: null, p95: null} } else {
            {name: $r.name, median: ($r.median_ms / $before.median_ms - 1), p95: ($r.p95_ms / $before.p95_ms - 1)}
        }
    }

    let want_summary = [($samples | math min) ($samples | math max) $n ($samples | math median)]
    let input = $"($samples | to nuon) at ($p)"

    assert (($samples | percentile $p) == ($sorted | get ($rank - 1))) $"($input): percentile is not the nearest-rank sample"
    assert (([$p $q] | math min) == $p or ($samples | percentile $q) <= ($samples | percentile $p)) $"($input): percentile falls from ($q) to ($p)"
    assert ([$summary.best_ms $summary.max_ms $summary.runs $summary.median_ms] == $want_summary) $"($input): summary ($summary | to nuon)"
    assert equal $summary.p95_ms ($samples | percentile 0.95) $"($input): the summary's p95"
    assert equal $summary.within ($summary.p95_ms <= $budget) $"($input): within at budget ($budget)"
    assert (($now | results-delta $earlier) == $want_delta) (
        $"($now | to nuon) against ($earlier | to nuon): ($now | results-delta $earlier | to nuon)"
    )
}

def bench-family []: nothing -> list<string> {
    let twenty = 1..20 | each { into float }

    [
        (prop bench (cases 60) {|k| bench-check $k })
        (seeds samples-summary [[19 [1.0 10.5 19.0 20.0 20] true] [18 [1.0 10.5 19.0 20.0 20] false]] {|c|
            let summary = $twenty | samples-summary $c.0
            assert equal [$summary.best_ms $summary.median_ms $summary.p95_ms $summary.max_ms $summary.runs] $c.1 "1..20"
            assert equal $summary.within $c.2 $"1..20: within at budget ($c.0)"
        })
        (seeds percentile [[$twenty 0.95 19.0] [[5.0 1.0 3.0] 0.95 5.0] [[7.0] 0.95 7.0] [$twenty 0.5 10.0]] {|c|
            assert (($c.0 | percentile $c.1) == $c.2) $"p($c.1) is ($c.0 | percentile $c.1)"
        })
    ] | flatten
}

# --- words-misuse against nushell's own parser ---

const WORD_SWITCHES = [[name short]; [brief b] [json null] [all a]]

def param [name: string, type: string, optional: bool, short: any]: nothing -> record {
    assert ($type in [switch named positional rest]) $"param ($name): no kind ($type)"
    assert ($short == null or $type == switch) $"param ($name): a ($type) with a short flag"
    {parameter_name: $name, parameter_type: $type, is_optional: $optional, short_flag: $short}
}

def signature-nu [params: list<record>]: nothing -> string {
    $params | each {|p|
        match $p.parameter_type {
            "switch" => ("--" + $p.parameter_name + (if $p.short_flag == null { "" } else { "(-" + $p.short_flag + ")" }))
            "named" => ("--" + $p.parameter_name + ": any")
            "positional" => ($p.parameter_name + (if $p.is_optional { "?" } else { "" }) + ": any")
            _ => ("..." + $p.parameter_name + ": any")
        }
    } | str join ", "
}

def words-check [key: string]: nothing -> nothing {
    let switches = some $"($key)/sw" $WORD_SWITCHES | each {|s| param $s.name switch true $s.short }
    let named = if (coin $"($key)/named") { [(param level named true null)] } else { [] }
    let required = draw $"($key)/req" 3
    let positionals = 0..<(draw $"($key)/pos" 3) | each {|i| param $"p($i)" positional ($i >= $required) null }
    let rest = if (chance $"($key)/rest" 4) { [(param rest rest true null)] } else { [] }
    let params = $switches ++ $named ++ $positionals ++ $rest
    let longs = $switches | each { $"--($in.parameter_name)" }
    let shorts = $switches | where short_flag != null | each { $"-($in.short_flag)" }
    let pool = $longs ++ $shorts ++ [--bogus -x --level --level=v a b "1"]
    let words = 0..<(draw $"($key)/n" 5) | each {|i| pick $"($key)/w/($i)" $pool }
    let misuse = words-misuse [[name params]; [f $params]] ($words | prepend f) []
    let parses = $"def f [(signature-nu $params)] {}; f ($words | str join ' ')" | nu-check
    let input = $"def f [(signature-nu $params)]; f ($words | str join ' ')"

    assert (($misuse == null) == $parses) $"($input): words-misuse says ($misuse | to nuon), nushell parses: ($parses)"
    assert ($misuse == null or ($misuse | str contains "dot f --help")) $"($input): ($misuse) names no help"
}

def words-seeds []: nothing -> list<string> {
    let table = [
        [name params];
        [status [(param brief switch true b) (param json switch true null)]]
        [log [(param run positional true null) (param level named true null)]]
        [explain [(param thing positional false null)]]
        [plan [(param mods rest true null) (param order switch true null)]]
        [module []]
        ["module adopt" [(param file positional false null)]]
        [internal [(param args rest true null)]]
    ]

    seeds words-misuse [
        [[status] null]
        [[status --brief --json] null]
        [[status -b] null]
        [[status --bogus] "dot status has no flag --bogus; dot status --help lists them"]
        [[status -x] "dot status has no flag -x; dot status --help lists them"]
        [[status --bogus --help] "dot status has no flag --bogus; dot status --help lists them"]
        [[status --help --bogus] null]
        [[status extra] "dot status takes no 'extra'; dot status --help says what it takes"]
        [[log] null]
        [[log 20261115T235825-yl6z --level WARN] null]
        [[log --level=WARN] null]
        [[log --level] "dot log: --level needs a value; dot log --help says which"]
        [[log --level WARN --bogus] "dot log has no flag --bogus; dot log --help lists them"]
        [[log a b] "dot log takes no 'b'; dot log --help says what it takes"]
        [[explain] "dot explain needs <thing>; dot explain --help says what it takes"]
        [[explain "-1"] null]
        [[plan a b c --order] null]
        [[module] null]
        [[module foo] "unknown command 'module foo'; dot module --help lists them"]
        [[module adopt] "dot module adopt needs <file>; dot module adopt --help says what it takes"]
        [[module adopt /etc/x] null]
        [[internal gen --anything] null]
        [[aply --force] null]
        [[] null]
    ] {|c| assert equal (words-misuse $table $c.0 [internal]) $c.1 $"dot ($c.0 | str join ' ')" }
}

def words-family []: nothing -> list<string> {
    (prop words-misuse (cases 120) {|k| words-check $k }) ++ (words-seeds)
}

# --- palette maths: condition-derived, blend-floor, hex, colors.json loading; herdr and bootvine on top of it ---

# what wallust derived from a night picture, blue but for a few lamps: a navy color0, a brown color8, a brown color4
const NIGHT = {
    special: {background: "#0B1116", foreground: "#E8C19C", cursor: "#9CA59D"}
    colors: {
        color0: "#000F29", color1: "#7B7E83", color2: "#768081", color3: "#736B64"
        color4: "#8B796A", color5: "#50899D", color6: "#A38160", color7: "#D7B18D"
        color8: "#957454", color9: "#7B7E83", color10: "#768081", color11: "#736B64"
        color12: "#8B796A", color13: "#50899D", color14: "#A38160", color15: "#E3CFBE"
    }
}
const BLUE = [{rgb: [0.1 0.3 0.5], count: 4000} {rgb: [0.2 0.2 0.2], count: 96}]
const WARM = [{rgb: [0.6 0.4 0.2], count: 4096}]
const GREY = [{rgb: [0.3 0.3 0.3], count: 4096}]
const LIGHT_THEME = path self ../../themes/atuel-light.json
# color8's saturation stays below this: the background's hue, thinned by the walk to white or black
const GREY_SATURATION_MAX = 0.2
const HUE_SAME_DEG = 3.0
# below this chroma (saturation times value) a quantized colour's hue is noise
const HUE_CHROMA_MIN = 0.12
const BLEND_RATIOS = [1.5 3.0 4.5 7.0]
const SLOT_BAD = ["zzz" "#12345" "#GGGGGG" "123456" ""]
const COLOR_SLOTS = 16
# dark: chroma above about 0.18 leaves color8 too much hue for a grey, the most colourful theme (#011627) is 0.15
const DARK_BG_VALUE_MAX = 0.26
const DARK_BG_CHROMA_MAX = 0.15
# keeps a black background's saturation finite
const VALUE_EPSILON = 0.001
const LIGHT_BG_VALUE_MIN = 0.85
const LIGHT_BG_SATURATION_MAX = 0.15

# A background as wallust derives one: dark in the conditioned band, or a near-white light one.
def gen-background [key: string]: nothing -> string {
    let hue = unit $"($key)/h"
    let s = unit $"($key)/s"
    let v = unit $"($key)/v"

    let light = chance $"($key)/light" 4

    let hsv = if $light { [$hue ($s * $LIGHT_BG_SATURATION_MAX) (1.0 - $v * (1.0 - $LIGHT_BG_VALUE_MIN))] } else {
        let value = $v * $DARK_BG_VALUE_MAX
        [$hue ([1.0 ($s * $DARK_BG_CHROMA_MAX / ([$value $VALUE_EPSILON] | math max))] | math min) $value]
    }

    let rgb = hsv-to-rgb $hsv.0 $hsv.1 $hsv.2
    assert equal ($rgb | is-light) $light $"gen-background ($key): ($rgb | to nuon) is on the other side of is-light"
    $rgb | rgb-to-hex --prefix "#"
}

def gen-wal [key: string]: nothing -> record {
    {
        special: {background: (gen-background $"($key)/bg"), foreground: (gen-hex $"($key)/fg"), cursor: (gen-hex $"($key)/cursor")}
        colors: (0..<$COLOR_SLOTS | each {|i| {$"color($i)": (gen-hex $"($key)/c($i)")} } | into record)
    }
}

def gen-picture [key: string]: nothing -> table {
    0..<(draw $"($key)/n" 4) | each {|i|
        {rgb: [(unit $"($key)/r($i)") (unit $"($key)/g($i)") (unit $"($key)/b($i)")], count: ((draw $"($key)/c($i)" 4096) + 1)}
    }
}

def chroma [rgb: list<float>]: nothing -> float {
    assert ($rgb | all { $in >= 0 and $in <= 1 }) $"chroma: ($rgb | to nuon) is no rgb in 0 to 1"
    let hsv = $rgb | rgb-to-hsv
    $hsv.1 * $hsv.2
}

def hue-same [a: string, b: string]: nothing -> bool {
    let x = $a | hex-to-rgb
    let y = $b | hex-to-rgb
    (chroma $x) < $HUE_CHROMA_MIN or (chroma $y) < $HUE_CHROMA_MIN or (hue-apart $x $y) <= $HUE_SAME_DEG
}

# A conditioned palette holds the floors, color0, color8 and a second pass; accent: the slot color4 takes.
def derived-check [wal: record, picture: table, accent: any]: nothing -> nothing {
    let input = $"($wal | to nuon) on ($picture | to nuon)"
    let out = $wal | condition-derived $picture
    let bg = $out.special.background | hex-to-rgb
    let slot = {|palette, name| if $name == foreground { $palette.special.foreground } else { $palette.colors | get $name } }
    let low = contrast-floors ($bg | is-light) | where {|f| not (passes (do $slot $out $f.slot | hex-to-rgb) $bg $f.ratio) } | get slot

    # color4 trades places with one slot of 1 to 6, color12 with that slot's bright twin
    let swaps = 1..6 | where {|a|
        let same = {|x, y| hue-same (do $slot $out $"color($x)") (do $slot $wal $"color($y)") }
        (do $same 4 $a) and (do $same 12 ($a + 8)) and (do $same $a 4) and (do $same ($a + 8) 12)
    }

    assert ($out.special.background == $wal.special.background) $"the background changed for ($input)"
    assert ($out.colors.color0 == $out.special.background) $"color0 is not the background for ($input)"
    assert (((do $slot $out color8 | hex-to-rgb | rgb-to-hsv).1) <= $GREY_SATURATION_MAX) $"color8 is no grey for ($input)"
    assert ($low | is-empty) $"below the floor: ($low | str join ' ') for ($input)"
    assert (if $accent == null { $swaps | is-not-empty } else { $accent in $swaps }) (
        $"color4 is on none of the hues it may take \(want ($accent | to nuon), fits ($swaps | to nuon)\) for ($input)"
    )
    assert (($out | condition-derived $picture) == $out) $"a second pass changes the palette for ($input)"
}

def blend-check [key: string]: nothing -> nothing {
    let bg = gen-hex $"($key)/bg" | hex-to-rgb
    let fg = gen-hex $"($key)/fg" | hex-to-rgb
    let from = (draw $"($key)/from" 50) / 100.0
    let step = ((draw $"($key)/step" 19) + 2) / 100.0
    let ratio = pick $"($key)/ratio" $BLEND_RATIOS
    let t = blend-floor $bg $fg $bg $from $step $ratio
    let blend = {|t| passes (mix $bg $fg $t) $bg $ratio }
    let input = $"($bg | rgb-to-hex) to ($fg | rgb-to-hex) from ($from) by ($step) at ($ratio)"

    if $t == null {
        assert (not (passes $fg $bg $ratio)) $"($input): null though the foreground passes"
    } else {
        assert (do $blend $t) $"($input): ($t) does not pass"
        assert ($t - $step < $from or not (do $blend ($t - $step))) $"($input): ($t) is not the lowest passing blend"
    }
}

# colors.json as palette-load reads it: valid, a slot broken or gone, malformed, missing.
def load-check [cache: path, key: string]: nothing -> nothing {
    let wal = gen-wal $"($key)/wal"
    let file = $cache | path join wal colors.json
    let slot = $"color(draw $"($key)/slot" $COLOR_SLOTS)"
    let kind = pick $"($key)/kind" [valid valid bad-slot gone-slot bad-special malformed missing]

    rm --force $file

    match $kind {
        "valid" => ($wal | to json | save $file)
        "bad-slot" => ($wal | update colors {|r| $r.colors | update $slot (pick $"($key)/bad" $SLOT_BAD) } | to json | save $file)
        "gone-slot" => ($wal | update colors {|r| $r.colors | reject $slot } | to json | save $file)
        "bad-special" => ($wal | update special.foreground (pick $"($key)/bad" $SLOT_BAD) | to json | save $file)
        "malformed" => ($wal | to json | str substring 0..(draw $"($key)/cut" 200) | save $file)
        _ => null
    }

    let got = with-env {XDG_CACHE_HOME: $cache} { {palette: (palette-load), rgb: (palette-rgb props.test)} }
    let light = if ($wal.special.background | hex-to-rgb | is-light) { "1" } else { "0" }

    if $kind == "valid" {
        assert ($got.palette != null and $got.palette.light == $light and $got.palette.c4 == $wal.colors.color4) (
            $"a valid colors.json loads as ($got.palette | to nuon)"
        )
        assert ($got.rgb != null) "a valid colors.json has no rgb"
        assert equal $got.rgb.bg ($wal.special.background | hex-to-rgb) "a valid colors.json's rgb background"
    } else {
        assert equal $got.palette null $"($kind) at ($slot) loads"
        assert equal $got.rgb null $"($kind) at ($slot) loads as rgb"
    }
}

def herdr-check [name: string, palette: record]: nothing -> nothing {
    let s = theme-custom $palette | into record
    let surface = $s.selection_bg | hex-to-rgb

    let low = $TEXT_FLOORS | transpose slot ratio | where {|f| not (passes ($s | get $f.slot | hex-to-rgb) $surface $f.ratio) }
        | each {|f| $"($f.slot) ($s | get $f.slot) below ($f.ratio):1" }

    assert equal $low [] $"($name): on selection_bg ($s.selection_bg)"
}

def palette-family [work: path]: nothing -> list<string> {
    let theme = open $LIGHT_THEME
    let dim = $NIGHT | update special.foreground "#707070"
        | update colors { merge {color4: "#473D60", color12: "#473D60", color7: "#5A5A5A"} }
    let floors = {|light| contrast-floors $light | each {|f| $"($f.slot)@($f.ratio)" } | sort }
    let text = {|slots| $slots | each { $"($in)@4.5" } }
    let accents = [1 2 3 5 6 8 9 10 11 13 14] | each { $"color($in)@3.0" }

    let floor_seeds = seeds contrast-floors [
        [true [foreground color4 color12]]
        [false [foreground color4 color12 color7 color15]]
    ] {|c| assert equal (do $floors $c.0) (do $text $c.1 | append $accents | sort) $"the floors of a palette with light ($c.0)" }

    let derived_seeds = seeds condition-derived [
        [$NIGHT $BLUE 5]
        [$NIGHT $WARM 4]
        [$NIGHT $GREY 4]
        [$NIGHT [] 4]
        [$dim $WARM 6]
        [($theme | select special colors) [] 4]
    ] {|c| derived-check $c.0 $c.1 $c.2 }

    let cache = $work | path join cache
    mkdir ($cache | path join wal)

    let load_seed = seeds palette-load [$theme] {|wal|
        $wal | to json | save --force ($cache | path join wal colors.json)
        let p = with-env {XDG_CACHE_HOME: $cache} { palette-load }
        assert ($p != null) "a light theme does not load"
        assert equal $p.light "1" "a light theme does not load as light"
    }

    let herdr_themes = seeds herdr-themes (glob ($THEMES | path join "*.json") | sort) {|f|
        herdr-check ($f | path parse | get stem) (open $f | palette-from-wal)
    }

    [
        (prop condition-derived (cases 30) {|k| derived-check (gen-wal $"($k)/wal") (gen-picture $"($k)/pic") null })
        $derived_seeds
        $floor_seeds
        (prop blend-floor (cases 60) {|k| blend-check $k })
        (seeds blend-floor-on-itself [$theme.special.background] {|hex|
            let bg = $hex | hex-to-rgb
            assert ((blend-floor $bg $bg $bg 0.0 0.05 3.0) == null) $"($hex) on itself passes"
        })
        (prop hex-round-trip (cases 60) {|k|
            let hex = gen-hex $k
            let lower = $hex | str lowercase
            assert equal ($lower | hex-to-rgb | rgb-to-hex --prefix "#") $hex $"($lower) comes back"
        })
        (prop rgb-to-hex (cases 60) {|k|
            let rgb = [(unit $"($k)/r") (unit $"($k)/g") (unit $"($k)/b")]
            let bytes = $rgb | rgb-to-hex | hex-rgb255
            assert ([0 1 2] | all {|i| (($bytes | get $i) - ($rgb | get $i) * 255 | math abs) <= 0.5 }) (
                $"($rgb | to nuon) became ($bytes | to nuon), not the nearest bytes"
            )
        })
        (prop palette-load (cases 40) {|k| load-check $cache $k })
        $load_seed
        $herdr_themes
        (prop herdr-random (cases 20) {|k| herdr-check $k (gen-wal $k | palette-from-wal) })
    ] | flatten
}

# --- boot: bootvine's hooks and console palette, hardening's cmdline, remote-unlock's teardown ---

const HOOK_POOL = [base udev systemd autodetect microcode modconf kms keyboard sd-vconsole block sd-encrypt encrypt filesystems fsck sd-bootvine]
# the install's own tokens that are no hardening: boot mode and two power or memory choices
const INSTALL_ONLY = [rw zswap.enabled nmi_watchdog]
const HARDEN_RELAXED = [init_on_alloc=0 init_on_free=0 iommu.strict=0 retbleed=stuff]
const HARDEN_DEFAULT_HAS = [init_on_alloc=1 init_on_free=1 iommu.strict=1 slab_nomerge]
const EXTRA_POOL = [nosmt init_on_alloc=0 init_on_free=0 iommu.strict=0 retbleed=stuff slab_nomerge mitigations=off]
const NEEDNET_LINES = [null "root=UUID=x quiet" "root=UUID=x rd.neednet=1 quiet" "rd.neednet=1" "rd.neednet=0" "x rd.neednet=10" "rd.neednet=1x"]

def hooks-check [key: string]: nothing -> nothing {
    let hooks = shuffled $"($key)/order" (some $"($key)/set" $HOOK_POOL)
    let installed = coin $"($key)/installed"
    let out = hooks-placed $hooks $installed
    let placing = $installed and "systemd" in $hooks and "sd-bootvine" not-in $hooks
    let after = $out | enumerate | where item == systemd | get --optional 0.index | default (-2)
    let input = $"($hooks | str join ' ') installed ($installed)"

    assert (($out | where $it != sd-bootvine) == ($hooks | where $it != sd-bootvine)) $"($input): the other hooks moved: ($out | str join ' ')"
    assert (not $placing or ($out | get --optional ($after + 1)) == "sd-bootvine") (
        $"($input): sd-bootvine not right after systemd: ($out | str join ' ')"
    )
    assert ($placing or $out == $hooks) $"($input): changed to ($out | str join ' ')"
    assert ((hooks-placed $out $installed) == $out) $"($input): a second pass changes ($out | str join ' ')"
}

def cmdline-palette-check [key: string]: nothing -> nothing {
    let palette = 0..<((draw $"($key)/n" 16) + 1) | each {|i|
        gen-hex $"($key)/($i)" | str substring 1.. | if (coin $"($key)/case/($i)") { str lowercase } else { $in }
    }

    let lines = palette-cmdline $palette
    let channels = $lines | each {|l| $l | split row "=" | last | split row "," | each { into int } }
    let back = 0..<($palette | length) | each {|i| $channels | each {|c| hex-byte ($c | get $i) } | str join }

    assert (($lines | each { split row "=" | first }) == [vt.default_red vt.default_grn vt.default_blu]) (
        $"($lines | to nuon) are not red, green, blue"
    )
    assert ($back == ($palette | str uppercase)) $"($palette | to nuon) comes back as ($back | to nuon)"
}

def harden-check [key: string]: nothing -> nothing {
    let extra = some $"($key)/extra" $EXTRA_POOL | where {|t| $t != "slab_nomerge" or (coin $"($key)/dup") }
    let extra = $extra | group-by { key-of $in } | values | each { first }
    let tokens = harden-tokens $extra
    let keys = $extra | each { key-of $in }
    let defaults = harden-tokens []

    assert (($tokens | each { key-of $in } | uniq | length) == ($tokens | length)) $"($extra | to nuon): a key twice in ($tokens | to nuon)"
    assert ($extra | all { $in in $tokens }) $"($extra | to nuon): an extra token went: ($tokens | to nuon)"
    assert ($defaults | where { (key-of $in) not-in $keys } | all { $in in $tokens }) (
        $"($extra | to nuon): a default of another key went: ($tokens | to nuon)"
    )
}

def boot-family [work: path]: nothing -> list<string> {
    let hook_seeds = seeds hooks-placed [
        [
            [base systemd autodetect microcode modconf kms keyboard sd-vconsole block sd-encrypt filesystems fsck] true
            [base systemd sd-bootvine autodetect microcode modconf kms keyboard sd-vconsole block sd-encrypt filesystems fsck]
        ]
        [[base systemd sd-bootvine block filesystems] true [base systemd sd-bootvine block filesystems]]
        [[base systemd block filesystems] false [base systemd block filesystems]]
        [[base udev block encrypt filesystems] true [base udev block encrypt filesystems]]
    ] {|c| assert ((hooks-placed $c.0 $c.1) == $c.2) $"got (hooks-placed $c.0 $c.1 | str join ' ')" }

    let cmdline_seed = seeds palette-cmdline [
        [["0b0e14" ff8000] ["vt.default_red=11,255" "vt.default_grn=14,128" "vt.default_blu=20,0"]]
    ] {|c| assert equal (palette-cmdline $c.0) $c.1 $"palette-cmdline of ($c.0 | str join ' ')" }

    let verbs = seeds hardening-system [[false []] [true $HARDEN_RELAXED]] {|c|
        let step = with-env {FORM_FACTOR: vm} { system {allow_smt: false, relax_mitigations: $c.0} }
        assert equal $step.target harden $"relax_mitigations ($c.0): the verb's target"
        assert equal $step.argv $c.1 $"relax_mitigations ($c.0): the verb's arguments"
    }

    # the install writes a subset of what boot/hardening keeps, so the first apply only adds
    let install_seed = seeds install-cmdline [$CMDLINE_TAIL] {|tail|
        let install = $tail | split row " " | where { (key-of $in) not-in $INSTALL_ONLY }
        assert ($install | is-not-empty) $"the install hardens nothing with '($tail)'"
        assert equal ($install | where $it not-in (harden-tokens [])) [] "the install sets what boot/hardening does not keep"
    }

    let harden_seeds = seeds harden-tokens [$HARDEN_DEFAULT_HAS] {|has|
        assert equal ($has | where $it not-in (harden-tokens [])) [] "the defaults lack a token"
        assert equal (harden-tokens $HARDEN_RELAXED | where $it in $has) [slab_nomerge] "relaxed keeps a hardening token of a relaxed key"
    }

    let files = [($work | path join initrd-wifi.conf) ($work | path join authorized_keys)]
    let cmdline = $work | path join cmdline
    let present_lines = [[] [0] [1] [0 1]] | each {|present| $NEEDNET_LINES | each {|line| {present: $present, line: $line} } } | flatten

    let teardown = seeds teardown-needed $present_lines {|c|
        rm --force ...$files $cmdline
        for i in $c.present { touch ($files | get $i) }
        if $c.line != null { $"($c.line)\n" | save $cmdline }
        let want = ($c.present | is-not-empty) or ($c.line != null and ("rd.neednet=1" in ($c.line | split row " ")))
        assert equal (teardown-needed $files $cmdline) $want $"with files ($c.present | to nuon) and cmdline ($c.line | to nuon)"
    }

    [
        (prop hooks-placed (cases 60) {|k| hooks-check $k })
        $hook_seeds
        (prop palette-cmdline (cases 40) {|k| cmdline-palette-check $k })
        $cmdline_seed
        (prop harden-tokens (cases 40) {|k| harden-check $k })
        $install_seed
        $harden_seeds
        $verbs
        $teardown
    ] | flatten
}

# --- apparmor profile flags ---

const PROFILE_NAMES = ["x" "foo-bar" "@{exec_path}"]
const PROFILE_PATHS = ["/usr/bin/x" "@{bin}/foo" ""]
const PROFILE_MODES = [complain enforce unconfined]
const PROFILE_OTHER_FLAGS = [attach_disconnected mediate_deleted]

def profile-flags-of [line: string]: nothing -> list<string> {
    $line | parse --regex 'flags=\((?<f>[^)]*)\)' | get --optional 0.f | default "" | split row "," | where $it != ""
}

def mode-of [line: string]: nothing -> string {
    let modes = profile-flags-of $line | where $it in [complain unconfined]
    assert (($modes | length) < 2) $"mode-of: ($line | to nuon) names ($modes | str join ' and ')"
    $modes | get --optional 0 | default enforce
}

def gen-profile-line [key: string]: nothing -> string {
    let mode = pick $"($key)/mode" $PROFILE_MODES
    let flags = (if $mode == enforce { [] } else { [$mode] }) ++ (some $"($key)/other" $PROFILE_OTHER_FLAGS)
    let path = pick $"($key)/path" $PROFILE_PATHS
    let head = ["profile" (pick $"($key)/name" $PROFILE_NAMES) $path] | where $it != "" | str join " "

    if ($flags | is-empty) { $"($head) {" } else { $"($head) flags=\(($flags | str join ','))" + " {" }
}

def profile-check [key: string]: nothing -> nothing {
    let line = gen-profile-line $"($key)/line"
    let mode = pick $"($key)/to" $PROFILE_MODES
    let out = $line | profile-mode $mode
    let others = {|l| profile-flags-of $l | where $it not-in [complain unconfined] }
    let head = {|l| $l | str replace --regex '\s*flags=\([^)]*\)' '' }
    let nested = $"  profile inner flags=\(complain) {"
    let text = ["# marker" $line $nested "  }" "}"] | str join "\n"
    let file = $text | text-mode $mode
    let input = $"($line | to nuon) to ($mode)"

    assert ((mode-of $out) == $mode) $"($input) gave ($out | to nuon)"
    assert ((do $others $out) == (do $others $line)) $"($input): other flags changed in ($out | to nuon)"
    assert ((do $head $out) == (do $head $line)) $"($input): the line beside its flags changed: ($out | to nuon)"
    assert (not ($out | str contains "flags=()")) $"($input): an empty flags list in ($out | to nuon)"
    assert (($out | profile-mode $mode) == $out) $"($input): a second pass changes ($out | to nuon)"
    assert ($file == $"(["# marker" $out $nested "  }" "}"] | str join "\n")\n") $"($input): text-mode gave ($file | to nuon)"
}

def apparmor-family []: nothing -> list<string> {
    [
        (prop profile-mode (cases 80) {|k| profile-check $k })
        (seeds profile-mode [
            ["profile x /usr/bin/x {" complain "profile x /usr/bin/x flags=(complain) {"]
            ["profile x /usr/bin/x flags=(attach_disconnected) {" complain "profile x /usr/bin/x flags=(complain,attach_disconnected) {"]
            ["profile x /usr/bin/x flags=(complain,attach_disconnected) {" enforce "profile x /usr/bin/x flags=(attach_disconnected) {"]
            ["profile x /usr/bin/x flags=(complain) {" enforce "profile x /usr/bin/x {"]
            ["profile x /usr/bin/x flags=(complain) {" unconfined "profile x /usr/bin/x flags=(unconfined) {"]
            ["profile x /usr/bin/x {" enforce "profile x /usr/bin/x {"]
            ["profile x /usr/bin/x flags=(unconfined,mediate_deleted) {" complain "profile x /usr/bin/x flags=(complain,mediate_deleted) {"]
        ] {|c| assert (($c.0 | profile-mode $c.1) == $c.2) $"got ($c.0 | profile-mode $c.1)" })
    ] | flatten
}

# --- the monitor layout's arithmetic ---

const SCALES = [1.0 1.25 1.5 1.6666666 2.0]
const RELATIONS = [left-of right-of above below]
const HZ_DECIMALS = ["" ".00" ".5" ".50" ".94" ".000000" ".32"]
const NOT_MODES = [highrr "1920x1080" "1920x1080@" "x@60" "1920x1080@60Hzz" "1920x1080@.5"]
const OUTPUTS = [DP-1 DP-2 HDMI-A-1]

def gen-monitor [key: string, name: string]: nothing -> record {
    {
        name: $name, width: ((draw $"($key)/w" 3200) + 640), height: ((draw $"($key)/h" 1800) + 480)
        scale: (pick $"($key)/scale" $SCALES), transform: (draw $"($key)/t" 8)
        x: ((draw $"($key)/x" 8000) - 4000), y: ((draw $"($key)/y" 8000) - 4000), refreshRate: (pick $"($key)/hz" [60.0 59.94 144.0])
    }
}

def monitor-check [key: string]: nothing -> nothing {
    let w = (draw $"($key)/w" 7000) + 640
    let h = (draw $"($key)/h" 4000) + 480
    let hz = (draw $"($key)/hz" 220) + 24
    let decimals = pick $"($key)/dec" $HZ_DECIMALS
    let mode = $"($w)x($h)@($hz)($decimals)(if (coin $"($key)/unit") { 'Hz' } else { '' })"
    let kept = $decimals | str replace --regex '0+$' '' | str replace --regex '^\.$' ''
    let normal = mode-normalize $mode
    let m = gen-monitor $"($key)/m" DP-1
    let o = gen-monitor $"($key)/o" DP-2
    let size = monitor-logical-size $m
    let osize = monitor-logical-size $o
    let upright = {width: ($m.width / $m.scale | math round | into int), height: ($m.height / $m.scale | math round | into int)}
    let relation = pick $"($key)/rel" $RELATIONS
    let at = position-relative $m $o $relation

    let touching = match $relation {
        "left-of" => ($at.x + $size.width == $o.x and $at.y == $o.y)
        "right-of" => ($at.x == $o.x + $osize.width and $at.y == $o.y)
        "above" => ($at.y + $size.height == $o.y and $at.x == $o.x)
        _ => ($at.y == $o.y + $osize.height and $at.x == $o.x)
    }

    let placed = 0..<(draw $"($key)/n" 4) | each {|i|
        {name: $"m($i)", x: ((draw $"($key)/px($i)" 8000) - 4000), y: ((draw $"($key)/py($i)" 8000) - 4000)}
    }

    let normalized = positions-normalize $placed
    let offsets = {|ps| $ps | each {|p| [($p.x - $ps.0.x) ($p.y - $ps.0.y)] } }
    let input = $"($m | to nuon) ($relation) ($o | to nuon)"

    assert ($normal == $"($w)x($h)@($hz)($kept)") $"($mode) normalizes to ($normal)"
    assert ((mode-normalize $normal) == $normal) $"($mode): a second pass changes ($normal)"
    assert (try { mode-normalize (pick $"($key)/bad" $NOT_MODES); false } catch { true }) "a mode that is none passes"
    assert ($size == (if $m.transform mod 2 == 1 { {width: $upright.height, height: $upright.width} } else { $upright })) (
        $"($input): logical size ($size | to nuon)"
    )
    assert $touching $"($input): placed at ($at | to nuon), not beside"
    assert (($placed | is-empty) or (($normalized.x | math min) == 0 and ($normalized.y | math min) == 0)) (
        $"($placed | to nuon) normalizes to ($normalized | to nuon)"
    )
    assert (($placed | is-empty) or (do $offsets $normalized) == (do $offsets $placed)) (
        $"($placed | to nuon): normalizing moved one monitor against another"
    )
}

def merge-check [key: string]: nothing -> nothing {
    let live = $OUTPUTS | each {|name| gen-monitor $"($key)/live/($name)" $name }

    let saved = some $"($key)/saved" $OUTPUTS | each {|name|
        {
            output: $name, mode: (pick $"($key)/sm/($name)" ["3840x2160@144" "1920x1080@60"])
            position: (pick $"($key)/sp/($name)" ["0x0" "1920x0"]), scale: (pick $"($key)/ss/($name)" $SCALES)
        }
    }

    let changes = some $"($key)/changed" $OUTPUTS | each {|name|
        let fields = some $"($key)/fields/($name)" [mode position scale] | default --empty [position]
        {output: $name, mode: "1920x1080@120", position: (pick $"($key)/cp/($name)" ["0x1296" "2304x0"]), scale: 1.0}
            | select output ...$fields
    }

    let out = monitors-merge $saved $live $changes
    let input = $"($saved | to nuon) with ($changes | to nuon)"

    assert (($out | get output) == ($saved | get output | append ($changes | get output) | uniq | sort)) (
        $"($input): outputs ($out | get output | to nuon)"
    )
    assert ($saved | where output not-in $changes.output | all { $in in $out }) $"($input): an untouched monitor changed: ($out | to nuon)"
    assert ($changes | all {|c| ($out | where output == $c.output | first | select ...($c | columns)) == $c }) (
        $"($input): a change did not land: ($out | to nuon)"
    )
    assert ((monitors-merge $out $live $changes) == $out) $"($input): a second merge changes ($out | to nuon)"
}

def monitor-family []: nothing -> list<string> {
    let uhd = {name: DP-1, width: 3840, height: 2160, scale: 1.6666666, transform: 0, x: 0, y: 0}
    let fhd = {name: HDMI-A-1, width: 1920, height: 1080, scale: 1.0, transform: 0, x: 2304, y: 0}
    let saved = [{output: DP-1, mode: "3840x2160@144", position: "0x0", scale: 1.666667}]
    let live = [($uhd | merge {refreshRate: 144.0}) ($fhd | merge {refreshRate: 60.0})]

    let exact = seeds monitors-exact [[{output: HDMI-A-1, position: "0x1296"}]] {|changes|
        assert equal (mode-normalize "1920x1080@59.94Hz") "1920x1080@59.94" "a 59.94 mode"
        assert equal (monitor-logical-size $uhd) {width: 2304, height: 1296} "a 4K monitor at 1.67"
        assert equal (position-relative $fhd $uhd below) {x: 0, y: 1296} "below a 4K monitor at 1.67"
        assert (try { position-relative $fhd $uhd beside; false } catch { true }) "an unknown relation passes"
        let seeded = monitors-merge $saved $live $changes | last
        assert equal $seeded {output: HDMI-A-1, mode: "1920x1080@60.00000", position: "0x1296", scale: 1.0} "an unsaved monitor"
    }

    (prop monitor-layout (cases 60) {|k| monitor-check $k }) ++ (prop monitors-merge (cases 40) {|k| merge-check $k }) ++ $exact
}

# --- small module helpers: their whole input space or a generated one against the rule they state ---

const NVIDIA_IDS = [
    [name id want];
    ["no nvidia card" 0x0000 none]
    ["Tesla GT200" 0x05e2 none]
    ["Fermi GF100" 0x06c0 none]
    ["Kepler GK104" 0x1180 470xx]
    ["Kepler GK208" 0x128b 470xx]
    ["Fermi GF119 above the cutoff" 0x104a none]
    ["Tesla GT218 above the cutoff" 0x10c3 none]
    ["Fermi GF117" 0x1140 none]
    ["Fermi GF114" 0x1201 none]
    ["Maxwell GM107" 0x1381 580xx]
    ["Volta GV100" 0x1db4 580xx]
    ["Turing TU102" 0x1e04 open]
    ["Ada AD102" 0x2684 open]
]
const WAKE_ROUTER = "192.168.178.29"
const WAKE_TUNNEL = "10.0.0.1"
const NODE_CLASSES = [Audio/Source Audio/Source/Virtual Audio/Sink Video/Source null]
const NODE_STATES = [RUNNING IDLE SUSPENDED null]
const KEYMAP_ROWS = [
    [console layout variant];
    [us us -]
    [de de -]
    [de-latin1 de -]
    [us-acentos us intl]
    [de-latin1-nodeadkeys de nodeadkeys]
    [fr fr -]
]
const KEYMAP_MAP = "# Generated
us			us	pc105+inet	-		terminate:ctrl_alt_bksp				en-US,en
de			de	pc105		-		terminate:ctrl_alt_bksp				de-DE,de-AT,de
de-latin1		de	pc105		-		terminate:ctrl_alt_bksp				-
us-acentos		us	pc105		intl		terminate:ctrl_alt_bksp				-
de-latin1-nodeadkeys	de	pc105		nodeadkeys	terminate:ctrl_alt_bksp				-
"
const PAIRING_IDS = [NAS PHONE LAPTOP]
const PAIRING_ADDRESSES = ["dynamic" "tcp://10.0.0.1:22000" "tcp://10.0.0.2:22000" "quic://h:22000"]

def wake-family []: nothing -> list<string> {
    let configs = [
        {router: $WAKE_ROUTER, router_tunnel: $WAKE_TUNNEL} {router: $WAKE_ROUTER, router_tunnel: null}
        {router: null, router_tunnel: $WAKE_TUNNEL}
    ]

    let rows = [true false] | each {|home| [true false] | each {|wg| [wg0 wlan0 ""] | each {|dev| $configs | each {|config|
        [[home wg dev config]; [$home $wg $dev $config]]
    } } } } | flatten | flatten | flatten | flatten

    seeds wake $rows {|c|
        let home = $c.home
        let wg = $c.wg
        let dev = $c.dev
        let config = $c.config
        let blocked = not $home and (not $wg or $dev != wg0)
        let away = if $config.router_tunnel != null { $config.router_tunnel } else if $dev == wg0 { $config.router }
        let router = if $config.router == null { null } else if $home { $config.router } else { $away }
        let input = $"home ($home), wg ($wg), dev ($dev | to nuon), ($config | to nuon)"

        assert (((reach-blocker $home $wg $dev) != null) == $blocked) $"($input): reach-blocker says ((reach-blocker $home $wg $dev) | to nuon)"
        assert ((router-address $config $home $dev) == $router) (
            $"($input): router-address ((router-address $config $home $dev) | to nuon), want ($router | to nuon)"
        )
    }
}

def mic-check [key: string]: nothing -> nothing {
    let nodes = 0..<(draw $"($key)/n" 4) | each {|i|
        let class = pick $"($key)/c/($i)" $NODE_CLASSES
        let state = pick $"($key)/s/($i)" $NODE_STATES
        {} | if $class != null { insert properties {"media.class": $class} } else { $in } | if $state != null { insert state $state } else { $in }
    }

    let want = $nodes | any {|n| ($n.properties?."media.class"? | default "") in [Audio/Source Audio/Source/Virtual] and $n.state? == RUNNING }
    assert (($nodes | mic-recording) == $want) $"($nodes | to nuon) is not ($want)"
}

def gamemode-check [key: string]: nothing -> nothing {
    let device = pick $"($key)/device" [null 0 1]
    let vendor = pick $"($key)/vendor" [null amd nvidia intel]
    let level = pick $"($key)/level" [null high auto]
    let out = gpu-section $device $vendor $level
    let input = $"device ($device | to nuon), vendor ($vendor | to nuon), level ($level | to nuon)"

    # gpuclockctl tunes only amd and nvidia: any other card gets no section
    if $device == null or $vendor not-in [amd nvidia] {
        assert equal $out "" $input
        return
    }

    let amd = if $vendor == amd and $level != null { [$"amd_performance_level=($level)"] } else { [] }
    let want = ["[gpu]" "apply_gpu_optimisations=accept-responsibility" $"gpu_device=($device)"] ++ $amd
    assert equal $out ($want | each { $"($in)\n" } | str join) $input
}

def keymap-check [key: string]: nothing -> nothing {
    let rows = shuffled $"($key)/order" (some $"($key)/rows" $KEYMAP_ROWS)
    let entries = $rows | each {|r| $"($r.console)\t\t($r.layout)\tpc105\t($r.variant)\tterminate:ctrl_alt_bksp\t-" }
    let map = ["# Generated" ""] ++ $entries | str join "\n"
    let layout = pick $"($key)/layout" [us de fr xx]
    let variant = pick $"($key)/variant" ["" intl nodeadkeys]
    let more = coin $"($key)/more"
    let current = pick $"($key)/current" ($KEYMAP_ROWS.console | append "")
    let got = console-keymap (if $more { $"($layout),ru" } else { $layout }) (if $more { $"($variant)," } else { $variant }) $current $map
    let matching = $rows | where layout == $layout and variant == ($variant | default --empty "-") | get console
    let want = if $current in $matching { $current } else { $matching | get --optional 0 }

    assert ($got == $want) (
        $"($rows.console | to nuon) for ($layout) ($variant | to nuon) from ($current | to nuon) gave ($got | to nuon), want ($want | to nuon)"
    )
}

def pairing-xml [devices: list<record>, members: list<string>, extra: bool]: nothing -> string {
    let shared = $members | each {|id| $'<device id="($id)" introducedBy=""></device>' } | str join
    let versioning = if $extra { '<versioning type="staggered"><param key="maxAge" val="1"></param></versioning>' } else { "" }

    let rendered = $devices | each {|d|
        let addresses = $d.addresses | each { $"<address>($in)</address>" } | str join
        $'<device id="($d.id)" name="($d.name)">($addresses)(if $extra { "<paused>false</paused>" } else { "" })</device>'
    }

    $'<configuration version="51">
    <folder id="sync" label="sync" path="/home/user/sync" type="sendreceive">($shared)($versioning)</folder>
    ($rendered | str join "\n    ")
    <options><reconnectionIntervalS>60</reconnectionIntervalS>(if $extra { "<natEnabled>false</natEnabled>" } else { "" })</options>
</configuration>'
}

def pairing-check [key: string]: nothing -> nothing {
    let devices = some $"($key)/ids" $PAIRING_IDS | default --empty [NAS] | each {|id|
        {
            id: $id, name: (pick $"($key)/name/($id)" [lab-nas phone tab])
            addresses: (some $"($key)/addr/($id)" $PAIRING_ADDRESSES | default --empty [dynamic])
        }
    }

    let members = some $"($key)/members" $devices.id
    let base = pairing-xml $devices $members false | pairing-read
    let shuffled_devices = shuffled $"($key)/dorder" $devices | each {|d| $d | update addresses (shuffled $"($key)/aorder/($d.id)" $d.addresses) }
    let reordered = pairing-xml $shuffled_devices (shuffled $"($key)/morder" $members) true | pairing-read
    let victim = pick $"($key)/victim" $devices

    let mutations = [
        (if ($devices | length) > 1 { pairing-xml ($devices | where id != $victim.id) $members false })
        (if ($members | is-not-empty) { pairing-xml $devices ($members | skip 1) false })
        (pairing-xml ($devices | each {|d| if $d.id == $victim.id { $d | update addresses [ "tcp://192.0.2.1:22000" ] } else { $d } }) $members false)
        (pairing-xml ($devices | each {|d| if $d.id == $victim.id { $d | update name renamed } else { $d } }) $members false)
    ] | compact

    let input = $"($devices | to nuon) members ($members | to nuon)"

    assert equal $base.devices.id ($devices.id | sort) $"($input): the devices read"
    assert equal $base.folders.0.devices ($members | sort) $"($input): the folder's members read"
    assert ($base.devices | all {|d| $d.addresses == ($devices | where id == $d.id | first | get addresses | sort) }) (
        $"($input): addresses read as ($base.devices | to nuon)"
    )
    assert ($reordered == $base) $"($input): order or settings change the pairing"
    assert ($mutations | all {|x| ($x | pairing-read) != $base }) $"($input): a changed pairing reads the same"
}

def module-family []: nothing -> list<string> {
    [
        (seeds nvidia-driver-for $NVIDIA_IDS {|c| assert ((nvidia-driver-for $c.id) == $c.want) $"($c.name): got (nvidia-driver-for $c.id)" })
        (wake-family)
        (prop mic-recording (cases 60) {|k| mic-check $k })
        (prop gpu-section (cases 40) {|k| gamemode-check $k })
        (prop console-keymap (cases 60) {|k| keymap-check $k })
        (seeds console-keymap [
            [us "" us us] [us "" "" us] [us intl us us-acentos] [de "" de-latin1 de-latin1] [de nodeadkeys de-latin1 de-latin1-nodeadkeys]
            ["de,ru" "nodeadkeys," de-latin1-nodeadkeys de-latin1-nodeadkeys] [de "" us de] [xx "" us null]
        ] {|c| assert equal (console-keymap $c.0 $c.1 $c.2 $KEYMAP_MAP) $c.3 $"($c | to nuon)" })
        (prop pairing-read (cases 30) {|k| pairing-check $k })
    ] | flatten
}

def main []: nothing -> nothing {
    let seed = $env.PROPS_SEED? | default $SEED_DEFAULT
    let start = date now
    let work = mktemp --directory --tmpdir dot-props-test-XXXXXX

    let families = [
        [name run];
        [state {|| state-family ($work | path join state) }] [log {|| log-family ($work | path join log) }] [options {|| options-family }]
        [platform {|| platform-family ($work | path join platform) }] [ini {|| ini-family ($work | path join ini) }] [bench {|| bench-family }]
        [words {|| words-family }] [palette {|| palette-family ($work | path join palette) }] [boot {|| boot-family ($work | path join boot) }]
        [apparmor {|| apparmor-family }] [monitor {|| monitor-family }] [modules {|| module-family }]
    ]

    let only = $env.PROPS_ONLY? | default "" | split row "," | where $it != ""
    let unknown = $only | where $it not-in $families.name
    if ($unknown | is-not-empty) { error make {msg: $"props.test: PROPS_ONLY names no family: ($unknown | str join ' ')"} }
    let chosen = $families | where {|f| ($only | is-empty) or $f.name in $only }

    $chosen | each {|f| mkdir ($work | path join $f.name) }

    let failures = $chosen | par-each --keep-order {|f|
        try { do $f.run } catch {|e| [$"($f.name) threw: ($e.msg) ($e.debug? | default '' | str substring 0..400)"] }
    } | flatten

    rm --recursive --force $work
    let took = (date now) - $start

    if ($failures | is-not-empty) {
        error make {msg: $"props.test: ($failures | length) failed with PROPS_SEED=($seed):\n($failures | str join "\n")"}
    }

    if $took > $TIME_MAX { print --stderr $"props.test: warn: took ($took), over its ($TIME_MAX) budget" }
}
