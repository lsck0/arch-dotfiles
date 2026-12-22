tea() {
    local token
    token=$(forgejo-credential token) || echo "tea: no lab token" >&2
    # GITEA_INSTANCE_URL and GITEA_INSTANCE_SSH_HOST, written by programming/forgejo from its secret
    (set -a && . "${XDG_CONFIG_HOME:-$HOME/.config}/forgejo/tea.env" && GITEA_TOKEN="$token" command tea "$@")
}
