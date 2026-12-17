#!/bin/sh
# fw-devtools.service's start and reload: its ruleset with owner_uid filled from the owners record, else every login's.
# pipefail (Arch's sh is bash): an unreadable ruleset fails the load instead of loading nothing
set -eu
set -o pipefail

owners=/var/lib/dotfiles/owners
login_uid_min=1000
login_uid_end=60000

{
    cat /etc/nftables.d/fw-devtools.nft
    if grep -q . "$owners" 2> /dev/null; then
        while read -r login || [ -n "$login" ]; do
            [ -n "$login" ] || continue
            # an owner since removed from passwd is skipped and named, the other owners still load
            if uid=$(id -u "$login" 2> /dev/null); then
                echo "add element inet fw_devtools owner_uid { $uid }"
            else
                echo "fw-devtools: owner $login has no uid, skipped" >&2
            fi
        done < "$owners"
    else
        getent passwd | while IFS=: read -r _ _ uid _; do
            if [ "$uid" -ge "$login_uid_min" ] && [ "$uid" -lt "$login_uid_end" ]; then
                echo "add element inet fw_devtools owner_uid { $uid }"
            fi
        done
    fi
} | /usr/sbin/nft -f -
