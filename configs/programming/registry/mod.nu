use module.nu *

export const meta = {packages: {pacman: [podman]}}

const SECRET = "configs/secrets/keys/registry.env"
# part of the login's key: a bump logs in once more, so the record takes this version's undo
const LOGIN_VERSION = 2

# docker's config.json keeps other logins and contexts: dot only merges its entry via `docker login`, password on stdin.
export def link [cfg: record] {
    if not (profile-has secrets) { return [] }
    let secret = $env.DOTFILES | path join $SECRET
    let target = xdg config containers auth.json
    let unlocked = secret-is-plaintext $secret
    let r = if $unlocked { env-file-load $secret } else { {} }
    let json = if $unlocked {
        let auth = $"($r.REGISTRY_USER):($r.REGISTRY_PASSWORD)" | encode base64
        {auths: {$r.REGISTRY_URL: {auth: $auth}}} | to json
    } else { file-trim $target null }
    [
        (if $json != null { file-text $target $"($json)\n" --mode 600 })
        (if (which docker | is-not-empty) {
            if $unlocked {
                # the undo names the url: it may run while locked, and sourcing the ciphertext would log out of docker hub
                let key = open --raw $secret | hash sha256 | $"($in)-($LOGIN_VERSION)"
                let login = 'set -a; . "$0"; printf %s "$REGISTRY_PASSWORD" | docker login --username "$REGISTRY_USER" --password-stdin "$REGISTRY_URL" >/dev/null'
                (exec "docker login" [sh -c $login $secret] --key $key --network --undo [docker logout $r.REGISTRY_URL])
            } else {
                # still declared while locked, so it is no orphan whose undo logs out
                exec "docker login" [docker login] --done
            }
        })
    ] | compact
}
