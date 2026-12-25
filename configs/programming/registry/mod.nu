use std/assert
use module.nu *

export const meta = {packages: {pacman: [podman]}}

# part of the login's key: a bump logs in once more, so the record takes this version's undo
const LOGIN_VERSION = 2

# docker's config.json keeps other logins and contexts: dot only merges its entry via `docker login`, password on stdin.
export def link [cfg: record] {
    if not (profile-has secrets) { return [] }
    let secret = secret-path keys registry.env
    let target = xdg config containers auth.json
    let unlocked = secret-is-plaintext $secret
    let r = if $unlocked { env-file-load $secret } else { {} }

    let json = if $unlocked {
        # basic auth splits at the first colon, and docker and podman look a login up by the bare host
        assert (not ($r.REGISTRY_USER | str contains ":")) "registry: a colon in the user moves part of it into the password"
        assert (not ($r.REGISTRY_URL | str contains "://")) $"registry: no client finds a login filed under ($r.REGISTRY_URL)"
        let auth = $"($r.REGISTRY_USER):($r.REGISTRY_PASSWORD)" | encode base64
        {auths: {$r.REGISTRY_URL: {auth: $auth}}} | to json
    } else { file-trim $target null }

    [
        (if $json != null { file-text $target $"($json)\n" --mode 600 })
        (if (command-exists docker) {
            if $unlocked {
                # the undo names the url: it may run while locked, and sourcing the ciphertext would log out of docker hub
                let key = open --raw $secret | hash sha256 | $"($in)-($LOGIN_VERSION)"
                let login = ('set -a; . "$0"; printf %s "$REGISTRY_PASSWORD"'
                    + ' | docker login --username "$REGISTRY_USER" --password-stdin "$REGISTRY_URL" >/dev/null')
                (exec "docker login" [sh -c $login $secret] --key $key --network --undo [docker logout $r.REGISTRY_URL])
            } else {
                # still declared while locked, so it is no orphan whose undo logs out
                exec "docker login" [docker login] --done
            }
        })
    ]
}
