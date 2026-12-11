#!/bin/sh
# Run a GUI app hardened, e.g. `confine -- discord`.
set -eu

USAGE="usage: confine [--] <command...>"
SLICE=confined.slice

case ${1:-} in
    -h | --help)
        echo "$USAGE: run a GUI app hardened"
        exit 0
        ;;
    --) shift ;;
esac

if [ $# -eq 0 ]; then
    echo "$USAGE" >&2
    exit 2
fi

unit=confine-${1##*/}-$$
scope=$unit-caller.scope

# service in a scope: scopes reject sandboxing, --wait alone survives ctrl-c; no NoNewPrivileges (blocks apparmor cx/px)
exec systemd-run --user --scope --quiet "--unit=$scope" -- \
    systemd-run --user --pipe --wait --quiet --collect --same-dir "--unit=$unit.service" "--slice=$SLICE" \
    -p ProtectKernelTunables=yes -p ProtectKernelLogs=yes -p ProtectKernelModules=yes -p ProtectControlGroups=yes \
    -p RestrictSUIDSGID=yes -p RestrictRealtime=yes -p LockPersonality=yes -p ProtectClock=yes \
    -p "BindsTo=$scope" -p "After=$scope" -- "$@"
