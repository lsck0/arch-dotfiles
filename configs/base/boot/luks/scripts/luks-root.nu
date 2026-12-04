# The LUKS partition under / and where its header backup lives in configs/secrets/keys; no root needed.

const HOSTNAME_FILE = "/etc/hostname"
const MAPPER_PREFIX = "/dev/mapper/"
const LUKS_FSTYPE = "crypto_LUKS"
const LUKS_HEADERS_DIR = "luks-headers"
const LUKS_HEADER_EXT = "img"

# The name of the LUKS partition / is opened from (nvme0n1p2), null when / is on no LUKS mapping.
export def luks-root-partition []: nothing -> any {
    let source = ^findmnt -n -o SOURCE / | str trim | split row "[" | first
    if not ($source | str starts-with $MAPPER_PREFIX) { return null }
    ^lsblk -J -lso NAME,TYPE,FSTYPE $source | from json | get blockdevices
    | where type == part and fstype == $LUKS_FSTYPE | get --optional 0.name
}

# This machine's header backup, relative to configs/secrets/keys.
export def luks-header-name []: nothing -> string {
    $"($LUKS_HEADERS_DIR)/(open --raw $HOSTNAME_FILE | str trim).($LUKS_HEADER_EXT)"
}
