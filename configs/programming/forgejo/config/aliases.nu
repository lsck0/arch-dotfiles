def --wrapped tea [...args] {
    let token = try { ^forgejo-credential token | str trim } catch { print --stderr "tea: no lab token"; "" }
    # GITEA_INSTANCE_URL and GITEA_INSTANCE_SSH_HOST, written by programming/forgejo from its secret
    let config = $env.XDG_CONFIG_HOME? | default ($nu.home-dir | path join .config)
    let instance = open --raw ($config | path join forgejo tea.env) | lines | parse "{name}={value}" | transpose --header-row --as-record
    if ($instance.GITEA_INSTANCE_URL? | is-empty) { error make {msg: "tea: tea.env names no instance, the token would go to gitea's default"} }
    if ($instance.GITEA_INSTANCE_SSH_HOST? | is-empty) { error make {msg: "tea: tea.env names no ssh host, tea would not know its own remotes"} }
    with-env ($instance | insert GITEA_TOKEN $token) {
        ^tea ...$args
    }
}
