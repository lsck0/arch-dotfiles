use module.nu *
use std/assert

export const meta = {backup: {secrets: true}, inputs: [~/.config/gh/hosts.yml /usr/bin/gh]}

const TOKEN_SHAPE = '^gh[a-z]_'
const HOSTS = "gh/hosts.yml"

export def token-file []: nothing -> path {
    let file = host-file (secret-path keys gh) token
    # keys/ is what git-crypt encrypts: anywhere else the token would be committed in the clear
    assert ($file | str contains /configs/secrets/keys/) $"gh: ($file) is not encrypted"
    assert (($file | path parse | get parent | path basename) != gh) $"gh: every machine would share ($file)"
    $file
}

# the owner's gh: a repo identity's GH_CONFIG_DIR (scripts/identity/envrc) or a set token would take its place
def --wrapped gh-owner [...args: string] {
    hide-env --ignore-errors GH_TOKEN GITHUB_TOKEN GH_CONFIG_DIR
    assert ($env.GH_TOKEN? == null) "gh-owner: GH_TOKEN answers for the owner"
    assert ($env.GITHUB_TOKEN? == null) "gh-owner: GITHUB_TOKEN answers for the owner"
    assert ($env.GH_CONFIG_DIR? == null) "gh-owner: a repo identity's login answers for the owner"
    assert not ($args | any { $in =~ $TOKEN_SHAPE }) "gh-owner: a token in argv, which every local user reads with ps"
    $in | ^gh ...$args
}

export def link [cfg: record] {
    let token = token-file
    if not (command-exists gh) or not (secret-is-plaintext $token) or (open --raw $token) !~ $TOKEN_SHAPE { return [] }
    assert ($HOSTS | str starts-with gh/) $"gh: gh writes its login under gh/, not ($HOSTS)"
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

    assert not ($token =~ '\s') "gh: the token holds a blank, gh printed more than the token"
    mkdir (token-file | path dirname)
    $"($token)\n" | save --force (token-file)
    assert ((open --raw (token-file) | str trim) == $token) $"gh: (token-file) does not read back as the token"
}
