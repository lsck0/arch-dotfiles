#!/bin/sh
# pkexec keeps only DISPLAY and XAUTHORITY: GDK_SCALE comes from the first argument, else the system layer's guess; the
# palette's dark or light from the second, else gtk's light default
case "$1" in
    [1-4])
        export GDK_SCALE="$1"
        shift
        ;;
    *) export GDK_SCALE=@SCALE@ ;;
esac
case "$1" in
    dark)
        export GTK_THEME=Adwaita:dark
        shift
        ;;
    light) shift ;;
esac
exec /usr/bin/gparted "$@"
