#!/usr/bin/env -S nu --no-config-file
use std/assert
const NOT_FOUND = 127

# Run <tool> [args...] in a tmux popup, -e with the pane dir's direnv env; a missing tool waits for a key.
def --wrapped main [...argv]: nothing -> nothing {
    let direnv = $argv.0? == "-e"

    if $direnv {
        let exported = do { ^direnv export json } | complete | get stdout
        let vars = if $exported == "" { {} } else { $exported | from json }
        let unset = $vars | items {|name, value| if $value == null { $name } } | compact

        for name in $unset { hide-env --ignore-errors $name }

        $vars | reject ...$unset | load-env
        assert not ($unset | any { $in in $env }) "popup: direnv unset a variable and the tool still sees it"
    }

    let argv = $argv | skip (if $direnv { 1 } else { 0 })
    let tool = $argv.0
    assert ($tool != "-e") "popup: -e goes ahead of the tool, once"

    if (which $tool | is-empty) {
        input --numchar 1 --suppress-output $"($tool) is not installed \(its package group is not on this machine\), press any key"
        exit $NOT_FOUND
    }

    exec $tool ...($argv | skip 1)
}
