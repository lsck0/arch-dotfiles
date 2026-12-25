# Git clone urls and checkout names from a full url or a github user/repo shorthand, and the repositories under a dir.

use std/assert

const GITHUB = "https://github.com"
# an owner has no dots, a repo may start with one (.github) but is no dot segment
const GITHUB_SHORTHAND = '^[A-Za-z0-9][A-Za-z0-9_-]*/(?!\.\.?$)[A-Za-z0-9_.-]+$'
# dependency and cache trees, never searched for repositories
const SEARCH_PRUNED = [.cache .cargo .direnv .venv elpa node_modules target vendor]
# a linked worktree's .git file; a submodule's points into the parent's .git/modules instead
const WORKTREE_GITDIR = '^gitdir: .*/worktrees/[^/]+/?$'

# A url (with a scheme, or scp-like git@) as given, user/repo as its github https url, null for anything else.
export def repository-url [spec: string]: nothing -> oneof<string, nothing> {
    if $spec =~ '://' or ($spec | str starts-with "git@") { return $spec }
    if $spec !~ $GITHUB_SHORTHAND { return null }

    let url = $"($GITHUB)/($spec | str replace --regex '\.git$' '').git"
    assert not ($url | str contains "..") $"repository-url: ($url) leaves its owner"
    assert equal ($url | split row "/" | length) (($GITHUB | split row "/" | length) + 2) $"repository-url: ($url) is no owner and repo"
    $url
}

export def repository-name [url: string]: nothing -> string {
    let name = $url | str replace --regex '\.git$' '' | path basename
    if $name in ["" "." ".."] { error make {msg: $"($url) names no repository, a clone would land outside its root"} }
    $name
}

# A HEAD file's dir or a .git file found under a search dir as a repository, null for neither.
def repository-from-entry [entry: path]: nothing -> oneof<record, nothing> {
    if ($entry | path type) == file {
        assert equal ($entry | path basename) .git $"repository-from-entry: the file ($entry) is no .git file"
        let gitdir = open --raw $entry | lines | get 0? | default ""
        return (if $gitdir =~ $WORKTREE_GITDIR { {dir: ($entry | path dirname), kind: worktree} })
    }

    if ($entry | path join objects | path type) != dir or ($entry | path join refs | path type) != dir { return null }
    if ($entry | path basename) == .git { {dir: ($entry | path dirname), kind: checkout} } else { {dir: $entry, kind: bare} }
}

# Every checkout, bare repository or linked worktree at most depth levels below dir (a bare one a level more), sorted.
export def repository-find-under [dir: path, depth: int]: nothing -> table<dir: path, kind: string> {
    assert ($depth >= 0) $"repository-find-under: depth ($depth) finds nothing, not even ($dir)"
    assert ($dir | is-not-empty) "repository-find-under: no dir, find would walk the working dir"
    let pruned = $SEARCH_PRUNED | each { [-name $in -o] } | flatten
    let found = (^find $dir -maxdepth ($depth + 2) -type d "(" ...$pruned -path "*/.git/*" ")" -prune
        -o -type f -name HEAD -printf "%h\n" -o -type f -name .git -printf "%p\n")
    | lines | each {|entry| repository-from-entry $entry } | sort-by dir

    assert ($found | all { get dir | str starts-with $dir }) $"repository-find-under: a repository outside ($dir)"
    assert ($found | all {|r| not ($r.dir | str ends-with "/.git") }) "repository-find-under: a checkout's .git counts as a repository of its own"
    $found
}
