#!/bin/sh
# pkexec target under its own polkit action (key every call): the caller's command with group vpn-bypass, env cleared.
set -eu
uid=${PKEXEC_UID:?games-run: run it through pkexec}
exec setpriv --reuid="$uid" --regid=vpn-bypass --init-groups -- "$@"
