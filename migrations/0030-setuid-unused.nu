# base/pacman's privileged-binaries.hook drops setuid from the helpers nothing here uses on every later install of their
# package; this once from the copies in place.
export const layer = "system"

const SETUID_UNUSED = [/usr/bin/ksu /usr/bin/mount.ecryptfs_private /usr/lib/lxc/lxc-user-nic]

export def up []: nothing -> nothing {
    $SETUID_UNUSED | where { path exists } | each { ^chmod u-s,g-s $in } | ignore
}
