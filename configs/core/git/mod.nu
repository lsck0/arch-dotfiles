use module.nu *
use ../wallust/scripts/editor.nu [editor-roles]
use ../wallust/scripts/palette.nu [palette-rgb]
use std/assert

export const meta = {
    deps: [core/cli core/tmux core/wallust]
    packages: {pacman: [git git-delta git-lfs]}
    inputs: [/usr/bin/mergiraf /usr/bin/jj /usr/bin/gh]
}

export const options = {
    default_branch: {
        type: string
        default: master
        doc: "Branch git init starts with, init.defaultBranch"
        label: "Default branch"
        scope: user
    }
    pull_rebase: {
        type: bool
        default: true
        doc: "git pull rebases local commits instead of merging, pull.rebase"
        label: "Pull rebases"
        scope: user
    }
    side_by_side: {
        type: bool
        default: true
        doc: "delta shows diffs in two columns, delta.side-by-side"
        label: "Side-by-side diffs"
        scope: user
    }
    # no quote, backslash, comment sign or line break: the value goes into git's ini and jj's toml unescaped
    user_name: {
        type: "string?"
        default: null
        pattern: '^[^"\\#;\n]+$'
        doc: "Commit author name of a login that is not the owner, user.name; unset takes its profile's name"
        label: "Author name"
        scope: user
    }
    user_email: {
        type: "string?"
        default: null
        pattern: '^[^"\\#;\s]+@[^"\\#;\s]+$'
        doc: "Commit author email of a login that is not the owner, user.email; unset takes its profile's email"
        label: "Author email"
        scope: user
    }
}

const DELTA_THEME = "wal/delta.gitconfig"
const MERGIRAF_DRIVER = "mergiraf merge --git %O %A %B -s %S -x %X -y %Y -p %P -l %L"
const GH_HELPER = "!/usr/bin/gh auth git-credential"
const GH_HOSTS = [github.com gist.github.com]

# Renders [section, record] pairs as git ini; a list value repeats its key, one line per item.
def ini [sections: list<list>]: nothing -> string {
    let text = $sections | each {|section|
        $section.1 | items {|key, value| [$value] | flatten | each {|one| $"\t($key) = ($one)" } } | flatten
        | prepend $"[($section.0)]" | str join "\n"
    } | to text
    let keys = $sections | each { $in.1 | values | flatten | length } | math sum
    assert equal ($text | lines | length) (($sections | length) + $keys) "git: a line break in a value of the config"
    assert equal ($sections | each { first } | uniq --repeated) [] "git: a section written twice"
    $text
}

def jj-config [identity: oneof<record, nothing>]: nothing -> string {
    for value in ($identity | default {} | values) {
        assert not ($value =~ '["\\\n]') $"git: ($value | to nuon) would end jj's toml string"
    }
    let user = if $identity == null { "" } else { $"[user]\nname = \"($identity.name)\"\nemail = \"($identity.email)\"\n\n" }
    let text = $"#:schema https://docs.jj-vcs.dev/latest/config-schema.json\n\n($user)[ui]\ndefault-command = \"log\"\n"
    assert equal ($text | from toml | get --optional user.email) $identity.email? "git: jj would commit under another address"
    $text
}

export def link [cfg: record] {
    let dir = xdg config git
    # the owner's identity only when owner-unlocked (profile and YubiKey), never on profile selection alone
    let profile = profile-load | select name email
    let fallback = if (profile-has secrets) { {name: "", email: ""} } else { $profile }
    let own = {name: ($cfg.user_name | default $fallback.name), email: ($cfg.user_email | default $fallback.email)}
    let identity = if (owner-unlocked) { $profile } else if $own.name != "" and $own.email != "" { $own } else { null }
    assert ($identity == null or $identity.name != "") "git: an identity without a name"
    assert ($identity == null or $identity.email != "") "git: an identity without an address"
    let template = $dir | path join template

    let sections = [
        (if $identity != null { [user $identity] })
        [init {defaultBranch: $cfg.default_branch, templateDir: $template}]
        [pull {rebase: $cfg.pull_rebase}]
        [push {autoSetupRemote: true}]
        [core {pager: delta}]
        [interactive {diffFilter: "delta --color-only"}]
        [delta {syntax-theme: wal, line-numbers: true, navigate: true, side-by-side: $cfg.side_by_side}]
        [merge {conflictStyle: zdiff3}]
        (if (command-exists mergiraf) { ['merge "mergiraf"' {name: mergiraf, driver: $MERGIRAF_DRIVER}] })
        (if (command-exists git-lfs) {
            ['filter "lfs"' {clean: "git-lfs clean -- %f", smudge: "git-lfs smudge -- %f", process: "git-lfs filter-process", required: true}]
        })
        [include {path: [(xdg cache $DELTA_THEME) ($dir | path join forgejo.inc)]}]
        # the empty helper clears any inherited one, then gh answers
        ...(if (command-exists gh) { $GH_HOSTS | each {|host| [$'credential "https://($host)"' {helper: ["" $GH_HELPER]}] } } else { [] })
    ] | compact

    [
        (file-text ($dir | path join config) (ini $sections))
        (file-copy config/template/hooks/pre-commit ($template | path join hooks pre-commit) --mode 755)
        (if (command-exists mergiraf) { file-text ($dir | path join attributes) $"(^mergiraf languages --gitattributes)\n" })
        (if (command-exists jj) { file-text (xdg config jj config.toml) (jj-config $identity) })
        (link-commands scripts/wtree.nu)
        (shell-aliases git)
    ]
}

# On the raw background: delta draws in the terminal.
export def theme [cfg: record, wallpaper: string] {
    let palette = palette-rgb git
    if $palette == null { return [] }
    let roles = $palette | editor-roles $palette.bg

    let keys = {
        light: $roles.light
        plus-style: $"syntax ($roles.diff_add)"
        plus-emph-style: $"syntax ($roles.diff_add_text)"
        minus-style: $"syntax ($roles.diff_delete)"
        minus-emph-style: $"syntax ($roles.diff_delete_text)"
        line-numbers-plus-style: $roles.added
        line-numbers-minus-style: $roles.removed
        line-numbers-zero-style: $roles.line_number
        line-numbers-left-style: $roles.border
        line-numbers-right-style: $roles.border
        file-style: $"($roles.function) bold"
        file-decoration-style: $"($roles.border) ul"
        hunk-header-style: "file line-number syntax"
        hunk-header-decoration-style: $"($roles.border) box"
        hunk-header-file-style: $roles.function
        hunk-header-line-number-style: $roles.line_number
        commit-decoration-style: $"($roles.keyword) box"
        blame-palette: $"($roles.bg) ($roles.surface)"
        merge-conflict-ours-diff-header-style: $"($roles.added) bold"
        merge-conflict-theirs-diff-header-style: $"($roles.changed) bold"
    }

    assert ($roles.light in [true false]) $"git: delta reads light as a bool, not ($roles.light)"
    assert ($roles.diff_add != $roles.diff_delete) "git: added and removed lines share one background"
    let body = $keys | items {|key, value| $"    ($key) = ($value | to json)" } | str join "\n"

    file-text (xdg cache $DELTA_THEME) $"[delta]\n($body)\n" --generated
}
