#!/usr/bin/env -S nu --no-config-file
# Only the pins and their context variants stay, SMALL included; a pull landing another digest is removed.

use std/assert
use scripts/ollama-ensure-models.nu [SMALL LARGE EMBEDDING CODING LONG_CONTEXT SHORT_CONTEXT models-stale manifest-pinned pull-pinned]

const MANIFEST = '{"schemaVersion":2,"layers":[]}'

def prune-cases []: nothing -> nothing {
    let installed = [
        $LARGE.model $EMBEDDING.model $CODING.model $"($LONG_CONTEXT):latest" $"($SHORT_CONTEXT):latest"
        $SMALL.model "llama3:8b" $"($LARGE.model)-old" "qwen3-coder:latest"
    ]
    let got = models-stale $installed
    assert ($got | all { $in in $installed }) "a model that is not installed counted as stale"
    let want = [$SMALL.model "llama3:8b" $"($LARGE.model)-old" "qwen3-coder:latest"]

    assert equal $got $want "stale models"
    assert (models-stale [$LARGE.model $CODING.model] | is-empty) "a pinned model counted as stale"
}

# One pull-pinned run in dir: the local digest before and after the stub's pull, the registry's manifest text.
def pull [dir: path, entry: record, before: string, after: string, served: string]: nothing -> record {
    let calls = $dir | path join calls
    let digest = $dir | path join digest

    rm --force $calls
    $before | save --force $digest

    let run = with-env {PATH: ([($dir | path join bin)] ++ $env.PATH), STUB_DIGEST: $after, STUB_DIR: $dir} {
        try {
            pull-pinned $entry {|m| open --raw $digest } {|e| manifest-pinned $e $served | ignore }
            null
        } catch {|e| $e.msg }
    }

    assert ((open --raw $digest) in [$before $after]) $"the stub left a digest of its own: (open --raw $digest)"
    {error: $run, calls: (if ($calls | path exists) { open --raw $calls | lines } else { [] })}
}

def pull-cases []: nothing -> nothing {
    let dir = mktemp --directory --tmpdir dot-ollama-test-XXXXXX
    let bin = $dir | path join bin

    mkdir $bin

    let stub = '#!/bin/sh
echo "$*" >> "$STUB_DIR/calls"
[ "$1" = pull ] && printf %s "$STUB_DIGEST" > "$STUB_DIR/digest"
exit 0
'

    $stub | save ($bin | path join ollama)
    ^chmod +x ($bin | path join ollama)
    let entry = {model: "test/model:8b", pin: ($MANIFEST | hash sha256)}
    let other = $'($MANIFEST) '
    assert (($other | hash sha256) != $entry.pin) "the foreign manifest is the pinned one"

    let cases = [
        [what before after served calls fails];
        ["already the pin" $entry.pin $entry.pin $other [] false]
        ["pinned manifest, pull lands the pin" "" $entry.pin $MANIFEST [$"pull ($entry.model)"] false]
        ["registry serves another manifest" "" $entry.pin $other [] true]
        ["an older local copy, registry moved on" "sha256:old" $entry.pin $other [] true]
        ["pull lands another digest" "" "sha256:other" $MANIFEST [$"pull ($entry.model)" $"rm ($entry.model)"] true]
    ]

    let runs = $cases | each {|c| $c | insert run (pull $dir $entry $c.before $c.after $c.served) }
    assert equal ($cases.fails | uniq | length) 2 "the cases only pass or only fail"

    rm --recursive --force $dir

    for r in $runs {
        assert equal $r.run.calls $r.calls $"($r.what): ollama calls"
        assert equal ($r.run.error != null) $r.fails $"($r.what): error ($r.run.error | to nuon)"
    }
}

def main [] {
    prune-cases
    pull-cases
}
