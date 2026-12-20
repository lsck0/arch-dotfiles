use module.nu *

export const meta = {backup: {secrets: true}, inputs: [~/.config/gh/hosts.yml /usr/bin/gh]}

const TOKEN_SHAPE = '^gh[a-z]_'
const HOSTS = "gh/hosts.yml"

export def token-file []: nothing -> path {
    host-file (secret-path keys gh) token
}

# the owner's gh: a repo identity's GH_CONFIG_DIR (scripts/identity/envrc) or a set token would take its place
def --wrapped gh-owner [...args: string] {
    hide-env --ignore-errors GH_TOKEN GITHUB_TOKEN GH_CONFIG_DIR
    $in | ^gh ...$args
}

export def link [cfg: record] {
    let token = token-file
    if not (command-exists gh) or not (secret-is-plaintext $token) or (open --raw $token) !~ $TOKEN_SHAPE { return [] }
    step gh-login --network --creates (xdg config $HOSTS)
}

export def gh-login []: nothing -> nothing {
    # file storage: plasma swaps the secret service to ksecretd, which hides a gnome-keyring token
    open --raw (token-file) | gh-owner auth login --insecure-storage --with-token
}

export def backup [cfg: record]: nothing -> nothing {
    let token = gh-owner auth token -h github.com | str trim

    if $token !~ $TOKEN_SHAPE {
        error make {msg: "gh auth token returned no token, run gh auth login first"}
    }

    mkdir (token-file | path dirname)
    $"($token)\n" | save --force (token-file)
}
