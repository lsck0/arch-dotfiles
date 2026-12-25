#!/usr/bin/env -S nu --no-config-file

const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join scripts lib proc.nu) [notify]
use ($REPO | path join scripts lib state.nu) [xdg]
use std/assert

const PROMPT = '(λ|❯|[$%#])[[:space:]]*$'
const PROMPT_TIMEOUT_MS = 600000
# "<sha256>  <path>" per allowed .herdr-create: a cloned repo's script never runs until allowed, like direnv allow
def trust-file []: nothing -> path { xdg state herdr create-allowed }

# Runs argv once the pane shows a prompt: herdr pane run drops keystrokes typed before direnv/devenv is ready.
def pane-run [pane: string, ...argv: string]: nothing -> nothing {
    assert ($argv | is-not-empty) $"herdr-open: nothing to run in pane ($pane)"
    assert ($pane != "") $"herdr-open: no pane for ($argv | str join ' ')"
    let ready = do { ^herdr pane wait-output --regex $PROMPT --timeout $PROMPT_TIMEOUT_MS $pane } | complete

    if $ready.exit_code != 0 {
        print --stderr $"herdr-open: no prompt in pane ($pane), not started: ($argv | str join ' ')"
        return
    }

    ^herdr pane run $pane ...$argv | ignore
}

def create-line [create: path]: nothing -> string {
    assert equal $create ($create | path expand) "herdr-open: trust is for the file, not for a link that may move"
    assert (($create | path basename) == .herdr-create) $"herdr-open: ($create) is no .herdr-create"
    # a line of its own in the trust file would allow another script
    if ($create | str contains "\n") { error make {msg: "herdr-open: a directory with a line break in its name is never allowed"} }
    $"(open --raw $create | hash sha256)  ($create)"
}

def create-allowed [create: path]: nothing -> bool {
    let trust = trust-file
    ($trust | path exists) and ((create-line $create) in (open --raw $trust | lines))
}

# Allow <dir>'s current .herdr-create; editing it afterwards needs a new allow.
def "main allow" [dir: path]: nothing -> nothing {
    let create = $dir | path join .herdr-create | path expand
    if not ($create | path exists) { error make {msg: $"no ($create)"} }
    let trust = trust-file
    let kept = if ($trust | path exists) { open --raw $trust | lines | where { not ($in | str ends-with $"  ($create)") } } else { [] }

    mkdir ($trust | path dirname)

    $kept | append (create-line $create) | to text | save --force $trust
    assert (create-allowed $create) $"herdr-open: ($create) is still refused after its allow"
    assert equal (open --raw $trust | lines | where { str ends-with $"  ($create)" } | length) 1 "herdr-open: an older version stays allowed"
}

# Focus the herdr workspace for <dir>, or create it with nvim, claude and zsh tabs (or run its allowed .herdr-create).
def main [dir: path, label?: string]: nothing -> nothing {
    let label = $label | default ($dir | path basename)
    assert ($label != "") $"herdr-open: ($dir) names no workspace"
    let listed = do { ^herdr workspace list } | complete

    let existing = if $listed.exit_code == 0 {
        $listed.stdout | from json | get result.workspaces | where label == $label | get --optional 0.workspace_id
    }

    if $existing != null {
        ^herdr workspace focus $existing | ignore
        return
    }

    let create = $dir | path join .herdr-create | path expand

    if ($create | path exists) and (ls --long $create | get 0.mode | str contains x) {
        if (create-allowed $create) { exec $create $label }
        let refused = $"($create)\nread it, then: herdr-open allow ($dir)"

        if not (notify herdr ".herdr-create not allowed" $refused) {
            print --stderr $"herdr-open: .herdr-create not allowed: ($refused)"
        }
    }

    let created = ^herdr workspace create --cwd $dir --label $label --focus | from json | get result
    let first_tab = $created.tab.tab_id
    assert ($first_tab != "") "herdr-open: herdr created no tab to start nvim in"
    assert ($created.workspace.workspace_id != "") $"herdr-open: herdr created no workspace for ($dir)"

    pane-run $created.root_pane.pane_id env NVIM_TMS=1 nvim
    ^herdr tab rename $first_tab nvim | ignore

    for app in [claude zsh] {
        let tab = ^herdr tab create --workspace $created.workspace.workspace_id --cwd $dir --no-focus
            | from json | get result
        assert ($tab.tab.tab_id != $first_tab) $"herdr-open: ($app) would take nvim's tab"
        ^herdr tab rename $tab.tab.tab_id $app | ignore
        if $app == claude { pane-run $tab.root_pane.pane_id claude }
    }

    ^herdr tab focus $first_tab | ignore
}
