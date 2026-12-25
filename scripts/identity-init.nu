#!/usr/bin/env -S nu --no-config-file
# Copies identity/envrc into a repo's .identity/ (git-ignored) and sources it from the repo's .envrc through direnv.

use std/assert
const SCRIPTS = path self | path expand | path dirname
use ($SCRIPTS | path join lib usage.nu) [die]

const TEMPLATE = $SCRIPTS | path join identity envrc
const ENVRC_LINE = "source_env_if_exists .identity/envrc"

def envrc-line-add [envrc: path]: nothing -> nothing {
    assert (($envrc | path basename) == .envrc) $"envrc-line-add: direnv never reads ($envrc)"
    let text = if ($envrc | path exists) { open --raw $envrc } else { "" }
    if $ENVRC_LINE in ($text | lines) {
        let last = $text | lines | where $it !~ '^\s*(#.*)?$' | last
        if $last != $ENVRC_LINE {
            print --stderr $"warning: lines after '($ENVRC_LINE)' in ($envrc) can override the identity"
        }
        return
    }
    let separator = if $text == "" or ($text | str ends-with "\n") { "" } else { "\n" }
    $"($separator)($ENVRC_LINE)\n" | save --append $envrc
    assert ((open --raw $envrc | lines | last) == $ENVRC_LINE) $"envrc-line-add: the identity is not the last word of ($envrc)"
}

# Give a repository its own customer identity, see scripts/identity/envrc.
def main [repo_dir?: path]: nothing -> nothing {
    let repo = $repo_dir | default "." | path expand
    if ($repo | path type) != dir { die --misuse $"not a directory: ($repo)" }
    if (which direnv | is-empty) { die "direnv missing: dot apply --packages" }

    let identity = $repo | path join .identity
    let sourced = $ENVRC_LINE | split row " " | last
    let installed = $identity | path join ($TEMPLATE | path basename)
    assert (($repo | path join $sourced) == $installed) $"identity-init: .envrc sources ($sourced), the template goes to ($installed)"
    mkdir $identity
    ^chmod 700 $identity
    "*\n" | save --force ($identity | path join .gitignore)
    ^install -m 644 $TEMPLATE $installed

    let env_file = $identity | path join env
    if not ($env_file | path exists) {
        ^install -m 600 /dev/null $env_file

        let name = do { ^git config --global user.name } | complete | get stdout | str trim
            | str replace --all '\' '\\' | str replace --all '"' '\"' | str replace --all '$' '\$' | str replace --all '`' '\`'

        assert ($name !~ '(^|[^\\])["$`]') $"identity-init: the shell would expand the name ($name)"

        [
            $'GIT_NAME="($name)"'
            "GIT_EMAIL="
            "# gpg key id from .identity/gnupg, signs git and jj commits"
            "GIT_SIGNING_KEY="
            ""
            "# TF_TOKEN_app_terraform_io="
        ] | to text | save --force $env_file
        print $"set GIT_EMAIL in ($env_file)"
    }

    envrc-line-add ($repo | path join .envrc)
    print $"run 'direnv allow ($repo)'"
}
