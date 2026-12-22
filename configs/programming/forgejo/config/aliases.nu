def --wrapped tea [...args] {
    let token = try { ^forgejo-credential token | str trim } catch { print --stderr "tea: no lab token"; "" }
    # GITEA_INSTANCE_URL and GITEA_INSTANCE_SSH_HOST, written by programming/forgejo from its secret
    let config = $env.XDG_CONFIG_HOME? | default ($nu.home-dir | path join .config)
    let instance = open --raw ($config | path join forgejo tea.env) | lines | parse "{name}={value}" | transpose --header-row --as-record
    with-env ($instance | insert GITEA_TOKEN $token) {
        ^tea ...$args
    }
}
