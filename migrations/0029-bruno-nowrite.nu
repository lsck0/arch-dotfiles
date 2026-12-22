# bruno-bin unpacked /opt/Bruno with its tarball's modes, the binary root's 0777: base/pacman's bruno-nowrite.hook
# drops go+w from every later install, this once from the one in place.
export const layer = "system"

const BRUNO = "/opt/Bruno"

export def up []: nothing -> nothing {
    if ($BRUNO | path exists) { ^chmod -R go-w $BRUNO }
}
