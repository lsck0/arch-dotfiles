#!/usr/bin/env -S nu --no-config-file
# banners-login.service: its glob takes every banner the install chain writes, and its command, run on a scratch
# issue.d with notify-send stubbed, sends each banner's text with no blank line.

use std/assert
use ini.nu [ini-rows]
use state.nu [CONFIG_ISSUE PENDING_ISSUE SECRETS_ISSUE]

const UNIT = path self services/banners-login.service
const ISSUE_DIR = "/etc/issue.d"
# stage.nu's own, private there
const STAGE_ISSUE = "/etc/issue.d/dotfiles-stage.issue"
const SHELL = "/usr/bin/sh -c '"

let rows = ini-rows (open --raw $UNIT) | where key != null
let glob = $rows | where key == ConditionPathExistsGlob | get 0.value
let pattern = $"^($glob | str replace --all '.' '\.' | str replace --all '*' '[^/]*')$"
for banner in [$CONFIG_ISSUE $PENDING_ISSUE $SECRETS_ISSUE $STAGE_ISSUE] {
    assert ($banner =~ $pattern) $"($glob) misses ($banner)"
}

let exec = $rows | where key == ExecStart | get 0.value
assert (($exec | str starts-with $SHELL) and ($exec | str ends-with "'")) $"ExecStart is no sh -c: ($exec)"
let dir = mktemp --directory --tmpdir dot-banners-test-XXXXXX
let issues = $dir | path join issue.d
mkdir $issues ($dir | path join bin)
let sent = $dir | path join sent
"#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$SENT\"\n" | save ($dir | path join bin notify-send)
^chmod +x ($dir | path join bin notify-send)
"\ndotfiles install chain finished, but these modules wait on the network it could not reach:\n  core/cli: offline\n\n" | save ($issues | path join dotfiles-pending.issue)
# systemd's $$ is one $
let script = $exec | str substring ($SHELL | str length)..<(-1) | str replace --all '$$' '$' | str replace --all $ISSUE_DIR $issues
let run = with-env {PATH: ($env.PATH | prepend ($dir | path join bin)), SENT: $sent} { ^sh -c $script | complete }
let args = if ($sent | path exists) { open --raw $sent | lines } else { [] }
rm --recursive --force $dir
assert equal $run.exit_code 0 $"the command failed: ($run.stderr)"
let want = [--transient -u critical -a dotfiles "Dotfiles install unfinished" "dotfiles install chain finished, but these modules wait on the network it could not reach:" "  core/cli: offline"]
assert equal $args $want "notify-send's arguments"
