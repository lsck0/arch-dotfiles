# The LUKS partition under / and where its header backup lives in configs/secrets/keys; no root needed.

use std/assert

const HOSTNAME_FILE = "/etc/hostname"
const MAPPER_PREFIX = "/dev/mapper/"
const LUKS_FSTYPE = "crypto_LUKS"
const LUKS_HEADERS_DIR = "luks-headers"
const LUKS_HEADER_EXT = "img"

# The name of the LUKS partition / is opened from (nvme0n1p2), null when / is on no LUKS mapping.
export def luks-root-partition []: nothing -> any {
    let source = ^findmnt -n -o SOURCE / | str trim | split row "[" | first
    if not ($source | str starts-with $MAPPER_PREFIX) { return null }
    let name = ^lsblk -J -lso NAME,TYPE,FSTYPE $source | from json | get blockdevices
        | where type == part and fstype == $LUKS_FSTYPE | get --optional 0.name

    # every caller writes /dev/<name>, and hands that to cryptsetup
    assert ($name != "") $"luks-root-partition: lsblk names no device under ($source)"
    assert ($name == null or $name !~ '[/\s]') $"luks-root-partition: ($name) is no bare device name"
    $name
}

# This machine's header backup, relative to configs/secrets/keys.
export def luks-header-name []: nothing -> string {
    let host = open --raw $HOSTNAME_FILE | str trim
    if $host !~ '^[\w.-]+$' { error make {msg: $"($HOSTNAME_FILE) holds no host name: ($host | to nuon)"} }
    let name = $"($LUKS_HEADERS_DIR)/($host).($LUKS_HEADER_EXT)"
    assert equal ($name | path split | length) 2 $"luks-header-name: ($name) is not a file of ($LUKS_HEADERS_DIR)"
    $name
}
