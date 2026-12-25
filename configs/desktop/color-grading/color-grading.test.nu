#!/usr/bin/env -S nu --no-config-file
# color-grading.py's offline tests (test/test-color-grading.py): nothing reaches the compositor or the running daemon.

use std/assert

const TEST = path self test/test-color-grading.py

def main [] {
    let run = ^python3 -I -B $TEST | complete
    if $run.exit_code != 0 { error make {msg: $"color-grading.test: ($run.stderr | str trim)"} }
    # an import that loses main exits 0 as well
    assert ($run.stderr =~ '(?m)^Ran [1-9]\d* tests?') $"color-grading.test: no case ran: ($run.stderr | str trim)"
}
