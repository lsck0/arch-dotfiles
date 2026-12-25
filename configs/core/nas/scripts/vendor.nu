# The NAS's vendor dir of re-downloadable installers, outside syncthing; modules keep their local copy while it is away.
use ../../../../platforms/homelab.nu [HOMELAB]
use ../../../../scripts/lib/network.nu [HOME_NETWORK WG_IFACE]
use std/assert

export const NAS_MOUNT = "/mnt/homelab"
# what an install from the vendor dir writes into its target: the source's file name, read back as what is installed
export const NAS_VENDOR_STAMP = ".installed-from"
# mnt-homelab.mount's conditions: off both a stat fails at once, on them a dead route hangs until TimeoutSec
const WG_LINK = $"/sys/class/net/($WG_IFACE)"

# null while the share is not reachable (away from home without wg0, no homelab platform, the NAS down).
export def nas-vendor-dir []: nothing -> any {
    assert not ($HOMELAB.nas.vendor | str starts-with "/") $"nas: ($HOMELAB.nas.vendor) would leave the share"
    assert ($WG_IFACE != "") "nas: without a link name /sys/class/net always exists, and a dead route hangs"
    if not (($HOME_NETWORK | path exists) or ($WG_LINK | path exists)) { return null }
    let dir = $NAS_MOUNT | path join $HOMELAB.nas.vendor
    if ($dir | path type) == dir { $dir }
}

# The newest file in vendor matching pattern by natural sort (versions in the name), null without one or a vendor dir.
export def nas-vendor-newest [vendor: any, pattern: string]: nothing -> any {
    assert not ($pattern | str contains "/") $"nas: ($pattern) is a path, not a file name's pattern"
    if $vendor == null { return null }
    glob ($vendor | path join $pattern) | sort --natural | last
}

# Whether candidate (a file name or version from the NAS) sorts naturally after installed, "" when none is.
export def nas-vendor-newer [installed: string, candidate: string]: nothing -> bool {
    assert not ($candidate | str contains "/") $"nas: ($candidate) is a path, it never equals the stamp's file name"
    $candidate != "" and $candidate != $installed and ([$installed $candidate] | sort --natural | last) == $candidate
}

# The newest zip in vendor matching pattern, whether it beats installed (stamp text), and a note while vendor is away.
export def nas-vendor-plan [vendor: any, installed: string, pattern: string]: nothing -> record {
    let zip = nas-vendor-newest $vendor $pattern
    let name = if $zip == null { "" } else { $zip | path basename }
    let kept = if $installed == "" { "nothing installed" } else { $"keeping ($installed)" }

    let plan = {
        zip: $zip
        name: $name
        newer: (nas-vendor-newer $installed $name)
        note: (if $vendor == null { $"the NAS vendor dir is not reachable, ($kept)" })
    }
    assert (not $plan.newer or $plan.zip != null) "nas: an install without its zip"
    assert ($vendor != null or not $plan.newer) "nas: an install while the NAS is away"
    assert equal ($plan.note == null) ($vendor != null) "nas: the note says when the NAS is away, and only then"
    $plan
}

# Moves dir to dir.pre-dotfiles-<time> when no vendor install wrote it (no stamp), so an install never deletes it.
export def nas-vendor-set-aside [dir: path]: nothing -> nothing {
    if not ($dir | path exists) or ($dir | path join $NAS_VENDOR_STAMP | path exists) { return }
    let aside = $"($dir).pre-dotfiles-(date now | format date '%Y%m%d%H%M%S')"
    # mv into an existing dir would hide it inside
    assert not ($aside | path exists) $"nas: ($aside) exists"
    mv $dir $aside
    assert ($aside | path exists) $"nas: ($dir) moved, but not to ($aside)"
    assert not ($dir | path exists) $"nas: ($dir) is still there, the install would delete it"
    print --stderr $"kept the existing ($dir) aside as ($aside)"
}
