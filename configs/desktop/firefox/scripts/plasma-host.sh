#!/usr/bin/bash
# plasma-browser-integration's native host, skipped where it has no display: a Qt app that aborts and dumps core
# without one, as under a headless Firefox (profile-create, playwright, an agent's check) or one started from a console
mapfile -d '' -t argv < "/proc/$PPID/cmdline"
for arg in "${argv[@]}"; do
    [[ $arg == --headless || $arg == -headless ]] && exit 0
done
[[ -z $QT_QPA_PLATFORM && -z $WAYLAND_DISPLAY && -z $DISPLAY ]] && exit 0
exec @HOST@ "$@"
