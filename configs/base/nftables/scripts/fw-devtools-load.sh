#!/bin/sh
# fw-devtools.service's start and reload: its ruleset with owner_uid filled from the owners record, else every login's.

owners=/var/lib/dotfiles/owners
login_uid_min=1000
login_uid_end=60000

{
    cat /etc/nftables.d/fw-devtools.nft
    if grep -q . "$owners" 2> /dev/null; then
        while read -r login; do
            [ -z "$login" ] || { uid=$(id -u "$login") && echo "add element inet fw_devtools owner_uid { $uid }"; }
        done < "$owners"
    else
        getent passwd | while IFS=: read -r _ _ uid _; do
            [ "$uid" -lt "$login_uid_min" ] || [ "$uid" -ge "$login_uid_end" ] ||
                echo "add element inet fw_devtools owner_uid { $uid }"
        done
    fi
} | /usr/sbin/nft -f -
