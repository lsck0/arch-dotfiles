#!/usr/bin/env -S nu --no-config-file
# Every toggle's status record (`get --json`, lib.nu's status-record) as one JSON list, sorted by name.
use lib.nu [TOGGLES_DIR]

const OPTIONS_VERB = 'def "main options"'

# names limits the list; --options adds the rows only the settings window edits
def main [...names: string, --options] {
    let scripts = if ($names | is-empty) {
        glob ($TOGGLES_DIR | path join toggle-*.nu)
    } else {
        $names | each {|name| $TOGGLES_DIR | path join $"toggle-($name).nu" }
    }

    $scripts | par-each {|script|
        let name = $script | path parse | get stem | str replace --regex '^toggle-' ''

        # a script that cannot start (missing or rewritten mid-sync) raises: one toggle's error, not the whole list's
        let reply = try { ^$script get --json | complete } catch { {exit_code: 127, stdout: ""} }

        # empty stdout parses as null without raising: a toggle that broke shows as an error, not as nothing
        let parsed = if $reply.exit_code == 0 { try { $reply.stdout | from json } catch { null } }
        let toggle = $parsed | default {name: $name, label: $name, state: error, text: error, states: [], on: false, available: true}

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
