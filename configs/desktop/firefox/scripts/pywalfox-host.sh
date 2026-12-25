#!/usr/bin/bash
# skipped headless: each host deletes the one per-user socket on exit, cutting the desktop Firefox off from themes
mapfile -d '' -t argv < "/proc/$PPID/cmdline"

for arg in "${argv[@]}"; do
    [[ $arg == --headless || $arg == -headless ]] && exit 0
done

# a second windowed Firefox too: its host cannot bind a live host's socket, yet still deletes it on exit
socket=${TMPDIR:-/tmp}/pywalfox_socket_$UID
probe='import socket, sys; socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM).connect(sys.argv[1])'
if [[ -S $socket ]] && /usr/bin/python -I -c "$probe" "$socket" 2> /dev/null; then
    exit 0
fi

# pywalfox reads $XDG_CACHE_HOME/wal/colors.json; the module writes one with contrast-solved slots (pywalfox-slots)
export XDG_CACHE_HOME=@CACHE@
exec @MAIN@ "$@"
