#!/usr/bin/env -S nu --no-config-file
# The dashboard only reads: a completed task's id stays taken, so the ids on screen still name the same tasks.

use std/assert

const HERE = path self .
const DASHBOARD = $HERE | path join scripts task-dashboard.nu

def ids []: nothing -> record {
    let tasks = ^task rc.gc=0 rc.verbose=nothing status:pending export | from json
    assert ($tasks | is-not-empty) "the scratch db holds no task"
    $tasks | reduce --fold {} {|task, acc| $acc | insert $task.description $task.id }
}

def main []: nothing -> nothing {
    if (which task | is-empty) {
        print --stderr "task-dashboard.test: skipped: needs task"
        return
    }

    let dir = mktemp --directory --tmpdir dot-task-test-XXXXXX
    let taskrc = $dir | path join task taskrc
    mkdir ($taskrc | path dirname) ($dir | path join data)
    $"confirmation=off\ndata.location=($dir | path join data)\n" | save $taskrc

    # the dashboard drops TASKDATA and reads the taskrc under the config dir
    with-env {XDG_CONFIG_HOME: $dir, TASKRC: $taskrc} {
        hide-env --ignore-errors TASKDATA
        for name in [first second third] { ^task rc.verbose=nothing add $name }
        ^task rc.verbose=nothing 1 done
        let before = ids
        let run = ^$DASHBOARD --print | complete
        assert equal $run.exit_code 0 $"the dashboard failed: ($run.stderr)"
        assert ($run.stdout | str contains "second") "the dashboard did not read the scratch db"
        assert equal (ids) $before "the dashboard renumbered the tasks"
    }

    rm --recursive --force $dir
}
