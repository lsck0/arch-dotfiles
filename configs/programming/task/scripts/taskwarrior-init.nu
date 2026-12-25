#!/usr/bin/env -S nu --no-config-file

use std/assert

const REPO = path self | path expand | path dirname --num-levels 5
const SCAFFOLD = $REPO | path join configs secrets skills l-agent-task-db scripts scaffold.nu
use ($REPO | path join scripts lib secrets.nu) [secret-is-plaintext]

# Scaffold an agent task db in a project dir (default: the current dir).
def main [project_dir?: path]: nothing -> nothing {
    # the scaffold lives in the owner's secrets submodule: absent without it, a git-crypt blob while locked
    if not (secret-is-plaintext $SCAFFOLD) {
        error make --unspanned {msg: $"taskwarrior-init: needs the unlocked secrets submodule \(($SCAFFOLD)\)"}
    }
    assert (open --raw $SCAFFOLD | str starts-with "#!") $"taskwarrior-init: ($SCAFFOLD) names no interpreter"
    exec $SCAFFOLD ($project_dir | default $env.PWD)
}
