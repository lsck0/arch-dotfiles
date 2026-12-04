#!/bin/sh
# Fills table inet portmaster_bypass's sets after nft -f, on start and reload alike; a missing source leaves its set empty.
for g in pentest libvirt-qemu; do
    gid=$(getent group "$g" | cut -d: -f3) && [ -n "$gid" ] && /usr/sbin/nft add element inet portmaster_bypass gids "{ $gid }"
done
gid=$(getent group vmnet | cut -d: -f3) && [ -n "$gid" ] && /usr/sbin/nft add element inet portmaster_bypass vmnet_gids "{ $gid }"
[ ! -s /run/trusted-network ] || /usr/sbin/nft add element inet portmaster_bypass trusted_links "{ $(paste -sd, /run/trusted-network) }"
[ ! -r /etc/NetworkManager/homelab.env ] || { . /etc/NetworkManager/homelab.env && /usr/sbin/nft add element inet portmaster_bypass lab_dns "{ $HOMELAB_DNS }"; }
true
