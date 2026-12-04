#!/bin/sh
# pkexec keeps only DISPLAY and XAUTHORITY: GDK_SCALE comes from the first argument, else the system layer's guess
case "$1" in
    [1-4])
        export GDK_SCALE="$1"
        shift
        ;;
    *) export GDK_SCALE=@SCALE@ ;;
esac
exec /usr/bin/gparted "$@"
