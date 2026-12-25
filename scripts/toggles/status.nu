#!/usr/bin/env -S nu --no-config-file
# Every toggle's status record (`get --json`, lib.nu's status-record) as one JSON list, sorted by name.

use std/assert

# not from lib.nu: this one constant would cost its whole parse at every refresh
const TOGGLES_DIR = path self .
const OPTIONS_VERB = 'def "main options"'
# nu parses a module once per process, and lib.nu costs a toggle more than its probe: a few children share it
const CHILDREN = 4

# {script, toggle} for each script from one nu that sources each in a scope of its own, toggle null where one raised. A
# script that does not parse, exits or prints would take the others along: then each runs alone.
def toggles-get [scripts: list<path>]: nothing -> list<record> {
    assert ($scripts | is-not-empty) "toggles-get: a child started with nothing to source"
    let calls = $scripts | each {|script|
        let file = $script | to nuon
        $"\(try { with-env {PROCESS_PATH: ($file)} { do { source ($file); main get --json } } | from json } catch { null }\)"
    }

    let records = try { ^nu --no-config-file -c $"[($calls | str join "\n")] | to json --raw" | complete | get stdout | from json } catch { null }

    if ($records | describe) =~ '^(list|table)' and ($records | length) == ($scripts | length) {
        return ($scripts | enumerate | each {|s| {script: $s.item, toggle: ($records | get $s.index)} })
    }

    $scripts | par-each {|script|
        {script: $script, toggle: (try { ^$script get --json | complete | if $in.exit_code == 0 { $in.stdout | from json } } catch { null })}
    }
}

# names limits the list; --options adds the rows only the settings window edits
def main [...names: string, --options] {
    let scripts = if ($names | is-empty) {
        glob ($TOGGLES_DIR | path join toggle-*.nu)
    } else {
        $names | each {|name| $TOGGLES_DIR | path join $"toggle-($name).nu" }
    }

    assert ($scripts | is-not-empty) $"status: no toggle-*.nu in ($TOGGLES_DIR)"
    assert ($CHILDREN > 0) $"status: ($CHILDREN) children read nothing"
    let shares = $scripts | enumerate | group-by --to-table {|e| $e.index mod $CHILDREN } | each { $in.items.item }

    let read = $shares | par-each {|share| toggles-get $share } | flatten
    assert (($read | length) == ($scripts | length)) $"status: asked ($scripts | length) toggles, ($read | length) came back"

    $read | par-each {|got|
        let script = $got.script
        let name = $script | path parse | get stem | str replace --regex '^toggle-' ''

        # a toggle that broke (missing or rewritten mid-sync) shows as an error, not as nothing
        let toggle = $got.toggle | default {name: $name, label: $name, state: error, text: error, states: [], on: false, available: true}

        if $options and (open --raw $script | str contains $OPTIONS_VERB) {
            # raised like the get reply: a broken options verb marks this toggle, never the whole list
            let rows = try { ^$script options | complete } catch {|err| {exit_code: 127, stdout: "", stderr: $err.msg} }
            let options = if $rows.exit_code == 0 { try { $rows.stdout | from json } catch { null } }
            let error = if $options != null { null } else if $rows.exit_code == 0 { "options printed no JSON" } else {
                $rows.stderr | str trim | lines | last | default $"options exited ($rows.exit_code)"
            }

            $toggle | insert options ($options | default []) | insert options_error $error
        } else {
            $toggle
        }
    } | sort-by name | to json --raw
}
