#!/bin/sh
# Fills table inet portmaster_bypass's sets after nft -f, on start and reload alike; a missing source leaves its set empty.
# A failed nft add is named on stderr (the journal) and makes the exit 1 once every set had its try.
failures=0

element_add() { # <set> <elements>
    /usr/sbin/nft add element inet portmaster_bypass "$1" "{ $2 }" && return
    failures=$((failures + 1))
    echo "portmaster-bypass-fill: adding { $2 } to $1 failed" >&2
}

for g in pentest libvirt-qemu; do
    gid=$(getent group "$g" | cut -d: -f3) && [ -n "$gid" ] && element_add gids "$gid"
done
gid=$(getent group vmnet | cut -d: -f3) && [ -n "$gid" ] && element_add vmnet_gids "$gid"
[ ! -s /run/trusted-network ] || element_add trusted_links "$(paste -sd, /run/trusted-network)"
[ ! -r /etc/NetworkManager/homelab.env ] || { . /etc/NetworkManager/homelab.env && element_add lab_dns "$HOMELAB_DNS"; }
[ "$failures" -eq 0 ] || exit 1
