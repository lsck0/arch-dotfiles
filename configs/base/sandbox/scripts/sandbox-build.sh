#!/usr/bin/env bash
# Run a command offline in the work dir, e.g. `sandbox-build -- cargo test` or `sandbox-build -w ./crate -- make`.
set -euo pipefail

USAGE="usage: sandbox-build [-w|--work <dir>] [--] <command...>"
# paths holding keys, tokens and browser or messenger sessions, one glob a line: relative to $HOME, or absolute
SENSITIVE_HOME=$(dirname -- "$(readlink -f -- "$0")")/../config/sensitive-home.txt
# identity-init's per-repo credentials and the envrc that sources them
IDENTITY=.identity
REPO=$(realpath -- "$(dirname -- "$(readlink -f -- "$0")")/../../../..")

usage_fail() {
    echo "$USAGE" >&2
    exit 2
}

work=$PWD
case ${1:-} in
    -h | --help)
        echo "$USAGE: run it offline, writable only in the work dir (default: here)"
        exit 0
        ;;
    -w | --work)
        [ $# -ge 2 ] || usage_fail
        work=$2
        shift 2
        ;;
    --work=*)
        work=${1#--work=}
        shift
        ;;
esac

[ "${1:-}" != -- ] || shift
[ $# -gt 0 ] || usage_fail
work=$(realpath --canonicalize-missing -- "$work")

# by path: systemd-run -p does not expand %t
runtime=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}

properties=(
    PrivateNetwork=yes NoNewPrivileges=yes ProtectSystem=strict ProtectHome=read-only PrivateTmp=yes
    ProtectKernelTunables=yes ProtectKernelModules=yes ProtectControlGroups=yes RestrictSUIDSGID=yes LockPersonality=yes
    # hidden, not read-only: connect() still reaches the bus, the agents, wayland and systemd --user's socket
    InaccessiblePaths=-/run/dbus PrivateIPC=yes
    # BindPaths, not ReadWritePaths: a /tmp work dir is missing under PrivateTmp (226/NAMESPACE)
    "BindPaths=\"$work\"" "InaccessiblePaths=\"$runtime\""
)

# read-only home still lets a build copy these out; systemd globs nothing, so the shell expands, split on newlines only
hide() {
    local IFS=$'\n' match
    for match in $1; do
        properties+=("InaccessiblePaths=\"-$match\"")
    done
}

shopt -s nullglob
while IFS= read -r path; do
    case $path in
        /*) hide "$path" ;;
        *) hide "$HOME/$path" ;;
    esac
done < "$SENSITIVE_HOME"

hide "$HOME/projects/*/$IDENTITY"
properties+=("InaccessiblePaths=\"-$work/$IDENTITY\"")

# the git-crypt key decrypts every secret: the module copy is under .git, the submodule's under .git/modules
properties+=(
    "InaccessiblePaths=\"-$REPO/configs/secrets\""
    "InaccessiblePaths=\"-$REPO/.git/git-crypt\""
    "InaccessiblePaths=\"-$REPO/.git/modules/configs/secrets/git-crypt\""
)

# what runs outside the sandbox later (apparmor's deny-exec-later); direnv's allow hash covers .envrc only, tms and
# herdr type a project's create script into a new shell
RUNS_LATER=(.git .githooks .husky .envrc devenv.nix devenv.yaml devenv.lock devenv.local.nix devenv.local.yaml .claude
    .mcp.json .tms-create .herdr-create)
# read-only only where it exists: a missing one (crate/.git under -w) the build may create, and the check below finds
top=()
for name in "${RUNS_LATER[@]}"; do
    properties+=("ReadOnlyPaths=\"-$work/$name\"")
    [ ! -e "$work/$name" ] || top+=(-o -path "$work/$name")
done

# read-only covers the work dir's top only: a new one deeper (target/.git, or crate/.git under -w) runs on the next cd
stamp=$(mktemp)
trap 'rm -f -- "$stamp"' EXIT
status=0
systemd-run --user --pty --wait --collect --quiet "--unit=sandbox-build-$$" "--working-directory=$work" \
    "${properties[@]/#/--property=}" -- "$@" || status=$?

# a dir find cannot read fails the run, what it did find is still named
# by ctime, which the build cannot backdate; the read-only ones skipped, git or an editor outside writes there
match=()
for name in "${RUNS_LATER[@]}"; do
    match+=(-o -name "$name" -o -path "*/$name/*")
done
planted=$(find "$work" \( -false "${top[@]}" \) -prune -o -cnewer "$stamp" \( "${match[@]:1}" \) -print) || { [ "$status" -ne 0 ] || status=1; }
if [ -n "$planted" ]; then
    echo "sandbox-build: the build wrote files that run outside the sandbox later; review or delete them:" >&2
    echo "$planted" >&2
    [ "$status" -ne 0 ] || status=1
fi
exit "$status"
