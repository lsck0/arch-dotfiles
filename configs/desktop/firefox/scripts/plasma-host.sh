#!/usr/bin/bash
# plasma-browser-integration's host, skipped without a display (headless Firefox): the Qt app aborts and dumps core
mapfile -d '' -t argv < "/proc/$PPID/cmdline"
for arg in "${argv[@]}"; do
    [[ $arg == --headless || $arg == -headless ]] && exit 0
done
[[ -z $QT_QPA_PLATFORM && -z $WAYLAND_DISPLAY && -z $DISPLAY ]] && exit 0
exec @HOST@ "$@"
