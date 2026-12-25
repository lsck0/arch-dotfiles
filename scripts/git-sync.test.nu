#!/usr/bin/env -S nu --no-config-file
use std/assert

const GIT_SYNC = path self git-sync.nu
const IDENTITY = {
    GIT_CONFIG_GLOBAL: /dev/null, GIT_CONFIG_SYSTEM: /dev/null, GIT_AUTHOR_NAME: t, GIT_AUTHOR_EMAIL: "t@example.com"
    GIT_COMMITTER_NAME: t, GIT_COMMITTER_EMAIL: "t@example.com"
}

def commit [dir: path, name: string]: nothing -> nothing {
    $name | save --force ($dir | path join $name)
    ^git -C $dir add $name
    ^git -C $dir commit --quiet -m $name
}

def head [dir: path]: nothing -> string {
    ^git -C $dir rev-parse HEAD | str trim
}

# The status the run printed for each repo, by name.
def statuses [run: record]: nothing -> record {
    $run.stdout | lines | parse --regex '^(?<name>\S+)\s+(?<status>.+)$' | transpose --as-record --header-row
}

def main [] {
    let work = mktemp --directory
    try {
        with-env $IDENTITY {
            let origin = $work | path join origin.git
            let base = $work | path join checkouts
            mkdir $base
            ^git init --quiet --bare --initial-branch master $origin
            ^git clone --quiet $origin ($base | path join seed) e> /dev/null
            commit ($base | path join seed) first
            ^git -C ($base | path join seed) push --quiet origin master
            for name in [behind dirty ahead] { ^git clone --quiet $origin ($base | path join $name) }
            commit ($base | path join seed) second
            ^git -C ($base | path join seed) push --quiet origin master
            "edited" | save --force ($base | path join dirty first)
            ^git -C ($base | path join ahead) pull --quiet
            commit ($base | path join ahead) third
            let dirty_head = head ($base | path join dirty)

            # one repo at a time: ahead's push is there for the ones after it, whichever comes first
            let run = with-env {GIT_SYNC_JOBS: "1"} { ^nu --no-config-file $GIT_SYNC $base | complete }
            assert equal $run.exit_code 0 $"clean run failed: ($run.stdout)($run.stderr)"
            let shown = statuses $run
            assert equal $shown.ahead "PUSHED" "a local commit is pushed"
            assert equal $shown.behind "PULLED" "a repo behind its upstream is pulled"
            assert equal $shown.dirty "UNSTAGED CHANGES, FETCHED" "local edits stop the pull, not the fetch"
            assert equal (head ($base | path join dirty)) $dirty_head "a dirty repo's HEAD moved"
            assert equal (open --raw ($base | path join dirty first)) "edited" "a dirty repo's edit was lost"
            assert equal (^git -C $origin rev-parse master | str trim) (head ($base | path join ahead)) "origin lacks the pushed commit"

            ^git -C ($base | path join behind) remote set-url origin ($work | path join gone.git)
            let failed = ^nu --no-config-file $GIT_SYNC ($base | path join behind) | complete
            assert equal $failed.exit_code 1 $"an unreachable remote exits 0: ($failed.stdout)"
            assert str contains $failed.stdout "FETCH FAILED"
        }
    } finally {
        rm --recursive --force $work
    }
}
