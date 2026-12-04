#!/bin/sh
# Resumes the newest session by id: --continue picks up only plain-cli sessions, not tui ones.
id=$(hermes -p system sessions list 2> /dev/null | awk '$NF ~ /^local-/ { print $NF; exit }')
if [ -n "$id" ]; then
    exec hermes -p system --resume "$id"
fi
exec hermes -p system
