#!/usr/bin/env -S nu --no-config-file
# The agent stays at the lab manager's version (never newer than its manager), its secret the one root is handed.

use std/assert
use ../../../platforms/homelab.nu [HOMELAB]
use mod.nu [meta]

const PKGBUILD = path self ../../../mirror/pkgbuilds/wazuh-agent/PKGBUILD

def main [] {
    if $HOMELAB.wazuh == null { return }
    let pkgver = open --raw $PKGBUILD | parse --regex '(?m)^pkgver=(?<v>\S+)$' | get 0.v
    assert equal $pkgver $HOMELAB.wazuh.version $"wazuh-agent ($pkgver), the lab's manager ($HOMELAB.wazuh.version)"
    assert ($HOMELAB.wazuh.secret in $meta.secrets) $"meta.secrets lacks the lab's ($HOMELAB.wazuh.secret)"
}
