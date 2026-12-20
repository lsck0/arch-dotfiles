#!/bin/sh
# The lab's forgejo token, read at each use as the lab re-mints it: `token` prints it, `get` answers git
token_file=/mnt/labtokens/forgejo-desktop.token
token=$(cat "$token_file" 2> /dev/null)

case "$1" in
    token) [ -n "$token" ] && printf '%s\n' "$token" ;;
    get)
        if [ -n "$token" ]; then
            printf 'password=%s\n' "$token"
        else
            echo "forgejo-credential: $token_file not readable" >&2
            echo quit=1
        fi
        ;;
esac
