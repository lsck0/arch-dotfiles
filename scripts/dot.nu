#!/usr/bin/env -S nu --no-config-file
# Parses only itself (the whole CLI costs 0.3 s); apply takes run.lock here, else pipeline-cli.nu would parse twice.

const LIB = path self | path expand | path dirname --num-levels 2 | path join scripts lib
const CLI = $LIB | path join dot-cli.nu
const PIPELINE_CLI = $LIB | path join pipeline-cli.nu
const PIPELINE_COMMANDS = [plan apply status set]
const HELP_WORDS = [--help -h]
# the pipeline command that writes the user layer, under run.lock
const LOCKED_COMMAND = "apply"
const SET_COMMAND = "set"
# a flag's shape as words-misuse reads it: -inf or -1e3 is a value
const FLAG_WORD = '^(--[a-z][a-z0-9-]*|-[a-zA-Z])(=.*)?$'
const FLAGS_END = "--"

use std/assert
use ($LIB | path join reexec.nu) [user-locked]

# the rest untyped: typed string, it refuses a bare true, false or null in argv before main runs (`dot set x false`);
# untyped, every word comes through as the text it was typed as
def --wrapped main [...args]: nothing -> nothing {
    let pipeline = ($args | get --optional 0) in $PIPELINE_COMMANDS and not ($args | any { $in in $HELP_WORDS })
    let words = if $pipeline and $args.0 == $SET_COMMAND { set-words $args } else { $args }
    assert (($words | length) >= ($args | length) - 1) $"dot: ($args | length) words went in, ($words | length) came out"
    assert ($words.0? == $args.0?) $"dot: the command ($args.0?) became ($words.0?)"
    let argv = [$nu.current-exe --no-config-file (if $pipeline { $PIPELINE_CLI } else { $CLI }) ...$words]

    if $pipeline and $args.0 == $LOCKED_COMMAND { user-locked --argv $argv }

    exec ...$argv
}

# dot set's words with its value as one json string, the flags first: nushell's argv parse reads a bare -1 as a flag,
# refuses an int past 64 bits and types the rest before main runs; words after a -- are never flags. A word with a glob
# character (a url's ?) comes through --wrapped as a glob, so each is made text first.
def set-words [typed: list]: nothing -> list<string> {
    let args = $typed | each { into string }
    assert ($args.0? == $SET_COMMAND) $"set-words: called for ($args.0?), only a set value is made json"
    assert ($FLAGS_END !~ $FLAG_WORD) $"set-words: ($FLAGS_END) counts as a flag and would move to the front"
    let end = $args | enumerate | where item == $FLAGS_END | get --optional 0.index
    let before = if $end == null { $args | skip 1 } else { $args | first $end | skip 1 }
    let after = if $end == null { [] } else { $args | skip ($end + 1) }
    let positional = ($before | where $it !~ $FLAG_WORD) ++ $after

    [$SET_COMMAND] ++ ($before | where $it =~ $FLAG_WORD) ++ ($positional | first 1) ++ ($positional | skip 1 | each { to json --raw })
}
