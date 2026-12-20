tea() {
    local token
    token=$(forgejo-credential token) || echo "tea: no lab token" >&2
    GITEA_INSTANCE_URL=https://git.lsck0.dev GITEA_INSTANCE_SSH_HOST=git.lsck0.dev GITEA_TOKEN="$token" command tea "$@"
}
