#!/usr/bin/env -S nu --no-config-file
# The same updates are announced once, also across a failed arch-audit and its recovery.

use std/assert
use checks.nu [env-args sandbox-dirs stubs-save]

const SCRIPT = path self scripts/update-check.nu
const UPDATES = "openssl 1-1 -> 1-2\nzlib 1-1 -> 1-2"

let dir = mktemp --directory --tmpdir dot-update-check-XXXXXX
let bin = $dir | path join bin
let sent = $dir | path join sent
let environment = sandbox-dirs $dir | merge {PATH: ([$bin ...$env.PATH] | str join ":"), DIR: $dir}

stubs-save $bin --shebang "#!/bin/sh" {
    checkupdates: 'cat "$DIR/updates"'
    arch-audit: '[ -e "$DIR/audit" ] || exit 1; cat "$DIR/audit"'
    notify-send: 'printf "%s\n" "$*" | tr "\n" " " >> "$DIR/sent"; echo >> "$DIR/sent"'
}

# The toasts one day's run sends; audit null: arch-audit fails.
def day [updates: string, audit: any]: nothing -> list<string> {
    $updates | save --force ($dir | path join updates)
    rm --force ($dir | path join audit) $sent
    if $audit != null { $audit | save ($dir | path join audit) }
    let run = ^env -i ...($environment | env-args) nu --no-config-file $SCRIPT | complete
    assert equal $run.exit_code 0 $run.stderr
    if $audit == null { assert ($run.stderr | str contains "arch-audit failed") "a failed audit is not said" }
    if ($sent | path exists) { open --raw $sent | lines } else { [] }
}

let days = [
    [name updates audit toasts names];
    ["first" $UPDATES "openssl" 1 "security fixes for: openssl"]
    ["the same" $UPDATES "openssl" 0 ""]
    ["the audit fails" $UPDATES null 0 ""]
    ["the audit is back" $UPDATES "openssl" 0 ""]
    ["a new advisory" $UPDATES "openssl\nzlib" 1 "security fixes for: openssl zlib"]
    ["openssl updated, the audit fails" "zlib 1-1 -> 1-2" null 1 "security fixes for: zlib"]
    ["the audit is back again" "zlib 1-1 -> 1-2" "zlib" 0 ""]
]

let failed = try {
    for d in $days {
        let toasts = day $d.updates $d.audit
        assert equal ($toasts | length) $d.toasts $"($d.name): ($toasts | to nuon)"
        assert ($toasts | all { str contains $d.names }) $"($d.name): ($toasts | to nuon)"
    }
    null
} catch {|e| $e }

rm --recursive --force $dir
if $failed != null { error make $failed }
