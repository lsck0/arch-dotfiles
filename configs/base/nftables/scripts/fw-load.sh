#!/bin/sh
# fw-egress.service's and fw-inbound.service's start and reload (`fw-load egress|inbound`): the ruleset with
# trusted_links filled from /run/trusted-network, egress also with the escape uids looked up on every load.
# pipefail (Arch's sh is bash): an unreadable ruleset fails the load instead of loading nothing
set -eu
set -o pipefail

rules=/etc/nftables.d
trusted=/run/trusted-network

links() {
    paste -sd, "$trusted"
}

# a user that is not there yet (tor on a fresh install) leaves its set empty
escape_uid() {
    if uid=$(id -u "$2"); then echo "add element inet fw_egress $1 { $uid }"; fi
}

case "${1:-}" in
    egress)
        # fail closed: a fill that does not load still leaves the bare kill switch
        {
            cat "$rules/fw-egress.nft" || exit 1
            [ ! -s "$trusted" ] || echo "add element inet fw_egress trusted_links { $(links) }"
            escape_uid tor_uid tor
            escape_uid fetch_uid alpm
            escape_uid resolver_uid systemd-resolve
            escape_uid timesync_uid systemd-timesync
        } | /usr/sbin/nft -f - || exec /usr/sbin/nft -f "$rules/fw-egress.nft"
        ;;
    inbound)
        # the ruleset first and on its own: a fill that fails leaves it loaded
        /usr/sbin/nft -f "$rules/fw-inbound.nft"
        [ ! -s "$trusted" ] || exec /usr/sbin/nft add element inet fw trusted_links "{ $(links) }"
        ;;
    *)
        echo "usage: fw-load egress|inbound" >&2
        exit 2
        ;;
esac
