def --wrapped tea [...args] {
    let token = try { ^forgejo-credential token | str trim } catch { print --stderr "tea: no lab token"; "" }
    with-env {GITEA_INSTANCE_URL: "https://git.lsck0.dev", GITEA_INSTANCE_SSH_HOST: "git.lsck0.dev", GITEA_TOKEN: $token} {
        ^tea ...$args
    }
}
