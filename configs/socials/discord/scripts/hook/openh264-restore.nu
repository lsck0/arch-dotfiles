#!/usr/bin/env -S nu --no-config-file
# discord's web client deletes the host's openh264 build as unused on every start: restore it from cisco's pinned binary

use std/assert
use ../../../../../scripts/lib/state.nu [xdg]
use core.nu [desktop-core]

const REPO = path self ../../../../..
const URL = "https://ciscobinary.openh264.org"
# sha256 of the .bz2 cisco serves, per library name the host asks for
const PINS = {
    # 2026-11-09
    "libopenh264-2.7.0-linux64.8.so": "44ad0dd2c5af2bac84d26f89f2eb4e268708b8739323d15d33837f7221ce4980"
}

def main []: nothing -> nothing {
    let cache = xdg cache discord-openh264
    let core = desktop-core | get --optional core
    let asar = $core | default "" | path join discord_desktop_core core.asar

    if $core == null or not ($asar | path exists) { return }
    let name = open --raw $asar | parse --regex '(?<n>libopenh264-[0-9.]+-linux64\.[0-9]+\.so)' | get --optional 0.n
    if $name == null { return }
    let dest = xdg config discord discord_asset_cache openh264 $name
    if ($dest | path exists) { return }
    let sha = $PINS | get --optional $name

    if $sha == null {
        print --stderr $"Discord wants an unpinned openh264 ($name): add its sha256 to PINS in openh264-restore.nu"
        exit 1
    }

    assert ($sha =~ '^[0-9a-f]{64}$') $"openh264-restore: ($name) has no sha256: ($sha)"
    let bz2 = $cache | path join $"($name).bz2"
    ^nu --no-config-file ($REPO | path join scripts dot.nu) internal fetch file $"($URL)/($name).bz2" $sha $bz2
    mkdir ($dest | path dirname)
    ^bunzip2 --stdout $bz2 | save --force --raw $"($dest).new"
    let magic = open --raw $"($dest).new" | first 4
    assert ($magic == 0x[7f 45 4c 46]) $"openh264-restore: ($bz2) unpacks to no ELF library: ($magic | encode hex)"
    mv --force $"($dest).new" $dest
}
