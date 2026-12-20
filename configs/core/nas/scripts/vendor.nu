# The NAS's vendor dir of re-downloadable installers, outside syncthing; modules keep their local copy while it is away.
use ../../../../platforms/homelab.nu [HOMELAB]
use ../../../../scripts/lib/network.nu [HOME_NETWORK WG_IFACE]

export const NAS_MOUNT = "/mnt/homelab"
# what an install from the vendor dir writes into its target: the source's file name, read back as what is installed
export const NAS_VENDOR_STAMP = ".installed-from"
# mnt-homelab.mount's conditions: off both a stat fails at once, on them a dead route hangs until TimeoutSec
const WG_LINK = $"/sys/class/net/($WG_IFACE)"

# null while the share is not reachable (away from home without wg0, no homelab platform, the NAS down).
export def nas-vendor-dir []: nothing -> any {
    if not (($HOME_NETWORK | path exists) or ($WG_LINK | path exists)) { return null }
    let dir = $NAS_MOUNT | path join $HOMELAB.nas.vendor
    if ($dir | path type) == dir { $dir }
}

# The newest file in vendor matching pattern by natural sort (versions in the name), null without one or a vendor dir.
export def nas-vendor-newest [vendor: any, pattern: string]: nothing -> any {
    if $vendor == null { return null }
    glob ($vendor | path join $pattern) | sort --natural | last
}

# Whether candidate (a file name or version from the NAS) sorts naturally after installed, "" when none is.
export def nas-vendor-newer [installed: string, candidate: string]: nothing -> bool {
    $candidate != "" and $candidate != $installed and ([$installed $candidate] | sort --natural | last) == $candidate
}

# The newest zip in vendor matching pattern, whether it beats installed (stamp text), and a note while vendor is away.
export def nas-vendor-plan [vendor: any, installed: string, pattern: string]: nothing -> record {
    let zip = nas-vendor-newest $vendor $pattern
    let name = if $zip == null { "" } else { $zip | path basename }
    let kept = if $installed == "" { "nothing installed" } else { $"keeping ($installed)" }

    {
        zip: $zip
        name: $name
        newer: (nas-vendor-newer $installed $name)
        note: (if $vendor == null { $"the NAS vendor dir is not reachable, ($kept)" })
    }
}

# Moves dir to dir.pre-dotfiles-<time> when no vendor install wrote it (no stamp), so an install never deletes it.
export def nas-vendor-set-aside [dir: path]: nothing -> nothing {
    if not ($dir | path exists) or ($dir | path join $NAS_VENDOR_STAMP | path exists) { return }
    let aside = $"($dir).pre-dotfiles-(date now | format date '%Y%m%d%H%M%S')"
    mv $dir $aside
    print -e $"kept the existing ($dir) aside as ($aside)"
}
