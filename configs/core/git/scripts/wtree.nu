#!/usr/bin/env -S nu --no-config-file
const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join scripts lib proc.nu) [succeeds]
use std/assert

const WORKTREES_DIR = "worktrees"
const BARE_DIR = ".bare"

def hold []: nothing -> nothing {
    input "enter to close..." | ignore
}

def worktrees-parse []: string -> table {
    let trees = $in | split row "\n\n" | where ($it | str trim) != "" | each {|block|
        let lines = $block | lines
        let field = {|key|
            $lines | where $it starts-with $"($key) " | each { str substring (($key | str length) + 1).. }
        }
        {path: (do $field worktree | first), branch: (do $field branch | get --optional 0), bare: ("bare" in $lines)}
    }
    assert ($trees | is-not-empty) "wtree: git lists the main worktree in every repo"
    assert ($trees | skip 1 | all { not $in.bare }) "wtree: only git's first entry is ever bare"
    $trees
}

def parent-shared [linked: table]: nothing -> any {
    assert ($linked.path | all { str starts-with "/" }) "wtree: a worktree path that is not absolute"
    if ($linked | is-empty) { return null }
    let counts = $linked.path | path dirname | uniq --count
    let max = $counts.count | math max
    let parent = $counts | where count == $max | sort-by { $in.value | str length } | first | get value
    assert ($parent in ($linked.path | path dirname)) $"wtree: no worktree lies in ($parent)"
    $parent
}

# Pick or create a branch's worktree with fzf; a new one goes where nvim's lua/lib/worktree.lua puts it.
def main []: nothing -> nothing {
    let listed = do { ^git worktree list --porcelain } | complete

    if $listed.exit_code != 0 {
        print --stderr "not a git repo"
        hold
        exit 1
    }

    let trees = $listed.stdout | worktrees-parse
    let main = $trees.0
    assert ($trees.path | uniq --repeated | is-empty) "wtree: git listed a worktree twice"
    let root = if ($main.path | path basename) == $BARE_DIR { $main.path | path dirname } else { $main.path }
    let repo = $root | path basename

    let branches = ^git for-each-ref '--format=%(refname)' refs/heads refs/remotes/origin | lines
        | each { str replace --regex '^refs/(heads|remotes/origin)/' "" } | where $it != HEAD | uniq
    let picked = $branches | str join "\n" | ^fzf "--prompt=worktree branch> " --print-query --height=100% | complete
        | get stdout | lines

    if ($picked | is-empty) or ($picked | last) == "" { return }
    assert (($picked | length) <= 2) "wtree: fzf prints the query and one selection, the last is the pick"
    let branch = $picked | last

    let existing = $trees | where branch == $"refs/heads/($branch)" | get --optional 0.path

    let worktree = if $existing != null { $existing } else {
        let slug = $branch | str replace --all "/" "-"
        let parent = parent-shared ($trees | skip 1)

        let worktree = if $parent != null {
            $parent | path join $slug
        } else if not $main.bare {
            $env.XDG_DATA_HOME? | default ($nu.home-dir | path join .local share) | path join $WORKTREES_DIR $repo $slug
        } else if ($main.path | path basename) == $BARE_DIR {
            $main.path | path dirname | path join branches $slug
        } else {
            $main.path | path join $slug
        }

        let added = try {
            if (succeeds git show-ref --verify --quiet $"refs/heads/($branch)") {
                ^git worktree add $worktree $branch
            } else if (succeeds git show-ref --verify --quiet $"refs/remotes/origin/($branch)") {
                ^git worktree add --track -b $branch $worktree $"origin/($branch)"
            } else {
                ^git worktree add -b $branch $worktree
            }
            true
        } catch { false }

        if not $added {
            print --stderr "worktree add failed"
            hold
            exit 1
        }

        $worktree
    }

    assert ($worktree != "") $"wtree: no directory for ($branch)"
    # in a target tmux reads a colon and a dot as the window and pane after the session, and would miss it
    let label = $"($repo)-($branch)" | str replace --all "/" "-" | str replace --all --regex '[.:]' "_"
    assert ($label !~ '[/.:]') $"wtree: ($label) is no session name"

    if ($env.HERDR_SESSION? | default "") + ($env.HERDR_ENV? | default "") != "" {
        ^herdr-open $worktree $label
    } else if ($env.TMUX? | default "") != "" {
        if not (succeeds tmux has-session -t $"=($label)") {
            ^tmux new-session -d -s $label -c $worktree
        }
        ^tmux switch-client -t $"=($label)"
    } else {
        cd $worktree
        exec $env.SHELL
    }
}
