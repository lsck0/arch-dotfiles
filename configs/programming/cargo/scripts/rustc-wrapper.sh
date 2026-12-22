#!/bin/sh
# sccache fails every compile when its redis is down: plain rustc then; the probe is cached so not paid per crate
host=@HOST@
port=@PORT@
cache="${XDG_RUNTIME_DIR:-$HOME/.cache}/sccache-probe-$host-$port"
cache_ttl_s=10

up=
if [ -f "$cache" ]; then
    age_s=$(($(date +%s) - $(stat -c %Y "$cache" 2> /dev/null || echo 0)))
    if [ "$age_s" -ge 0 ] && [ "$age_s" -lt "$cache_ttl_s" ]; then up=$(cat "$cache"); fi
fi
if [ -z "$up" ]; then
    if nc -z -w 1 "$host" "$port" 2> /dev/null; then up=yes; else up=no; fi
    printf '%s' "$up" > "$cache"
fi

# the server on a socket only this login reaches, never its default 127.0.0.1 port; base/xdg's app-dirs.conf, same path
SCCACHE_SERVER_UDS="${SCCACHE_SERVER_UDS:-${XDG_RUNTIME_DIR:-$HOME/.cache}/sccache.sock}"
export SCCACHE_SERVER_UDS
if [ "$up" = yes ]; then exec sccache "$@"; fi
exec "$@"
