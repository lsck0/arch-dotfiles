use module.nu *
use std/assert

# waydroid-container is never enabled: a session start activates it over D-Bus (id.waydro.Container)
export const meta = {packages: {pacman: [waydroid]}, volatile: true, writes: [/etc/waydroid-extra/images]}

export const options = {
    multi_windows: {type: bool, default: true, doc: "Each Android app in its own resizable window", label: "Multi-window"}
}

const IMAGE_TIMEOUT = 90min
const IMAGES_URL = "https://sourceforge.net/projects/waydroid/files/images"
const SYSTEM_URL = $"($IMAGES_URL)/system/lineage/waydroid_x86_64/lineage-20.0-20260927-VANILLA-waydroid_x86_64-system.zip/download"
const SYSTEM_SHA256 = "053552725bf4ae25e2d3f7e6f1947203294aa9d73dc17fe1f3abe646e5d3bd8a" # built 2026-09-27
const VENDOR_URL = $"($IMAGES_URL)/vendor/waydroid_x86_64/lineage-20.0-20260927-MAINLINE-waydroid_x86_64-vendor.zip/download"
const VENDOR_SHA256 = "d911b8353f6c807b94790b1c41c67e863a9f3dcd1cf3ec0232351398235afd7a" # built 2026-09-27
const IMAGES = "/etc/waydroid-extra/images"
const CONFIG = "/var/lib/waydroid/waydroid.cfg"
const FREEFORM = [
    development_settings_enabled enable_freeform_support force_resizable_activities enable_sizecompat_freeform
]
const PINS = $"($SYSTEM_SHA256) ($VENDOR_SHA256)"
const PINS_FILE = ".pins"
const STAGED = $"($IMAGES).new"
# the freeform settings live in the android userdata, which outlasts an image swap
const FREEFORM_STAMP = "waydroid-freeform"

def status []: nothing -> string { ^waydroid status | complete | get stdout }

export def system [cfg: record] {
    if not (command-exists waydroid) or $env.FORM_FACTOR? == "wsl" { return [] }
    assert ($SYSTEM_SHA256 =~ '^[0-9a-f]{64}$') $"system: ($SYSTEM_SHA256) is no sha256"
    assert ($VENDOR_SHA256 =~ '^[0-9a-f]{64}$') $"system: ($VENDOR_SHA256) is no sha256"
    let builds = [$SYSTEM_URL $VENDOR_URL] | each { parse --regex '-(?<day>\d{8})-' | get 0.day }
    assert equal $builds.0 $builds.1 "system: system.img and vendor.img come from two builds"
    let current = file-trim ($IMAGES | path join $PINS_FILE)

    let images = if $current != $PINS {
        [
            # about 1 GiB from sourceforge, slower than STEP_TIMEOUT allows on a throttled mirror
            (fetch-file $SYSTEM_URL $SYSTEM_SHA256 ($STAGED | path join system.img) --extract system.img --timeout $IMAGE_TIMEOUT)
            (fetch-file $VENDOR_URL $VENDOR_SHA256 ($STAGED | path join vendor.img) --extract vendor.img --timeout $IMAGE_TIMEOUT)
            (step images-swap --requires ($STAGED | path join vendor.img))
        ]
    }

    let status = status
    let up = $status | lines | any { $in =~ '^Session:.*RUNNING' }

    let freeform_set = $SYSTEM_STATE | path join $FREEFORM_STAMP | path exists

    if $cfg.multi_windows and not $up and not $freeform_set {
        log-note "waydroid: for freeform windows, apply again while a session runs (waydroid session start)"
    }

    [
        $images
        (if ($status | str contains "not initialized") {
            exec waydroid-init [waydroid init] --creates $CONFIG --network --requires ($IMAGES | path join $PINS_FILE)
        })
        # a merge planned before init would overwrite init's [waydroid] section with sectionless content
        (if ($CONFIG | path exists) {
            let props = {
                persist.waydroid.multi_windows: ($cfg.multi_windows | into string), persist.waydroid.cursor_on_subsurface: "true"
            }
            ini-merge $CONFIG {properties: $props} --then [waydroid upgrade --offline]
        })
        (udev-rules config/70-waydroid-devperm.rules --subsystem-match=drm --subsystem-match=video4linux)
        (if not $up { step devperm-tighten })
        (if $up and $cfg.multi_windows { step freeform --done=$freeform_set })
    ]
}

# Swaps both images in at once, so init never sees a system.img without its vendor.img.
export def images-swap []: nothing -> nothing {
    # one directory, so one file system: the rename cannot stop halfway
    assert equal ($STAGED | path dirname) ($IMAGES | path dirname) $"images-swap: ($STAGED) is elsewhere"
    assert ($STAGED != $IMAGES) $"images-swap: ($IMAGES) onto itself"
    for img in [system.img vendor.img] {
        if not ($STAGED | path join $img | path exists) {
            print $"waydroid: ($img) not fetched yet, not swapping"
            exit $EXIT_PENDING
        }
    }

    $PINS | save --force ($STAGED | path join $PINS_FILE)
    rm --recursive --force $IMAGES
    mv $STAGED $IMAGES
    assert equal (file-trim ($IMAGES | path join $PINS_FILE)) $PINS $"images-swap: ($IMAGES) does not name its pins"
    if not (status | str contains "not initialized") { ^waydroid upgrade --offline }
}

# Undoes the 0777 a session leaves on render nodes and cameras.
export def devperm-tighten []: nothing -> nothing {
    for node in (glob /dev/dri/renderD* | append (glob /dev/video*)) {
        assert ($node =~ '^/dev/(dri/renderD|video)\d+$') $"devperm-tighten: ($node)"
        let out = ^chmod o-rwx $node | complete
        # a node unplugged since the glob is quietly gone; anything else leaves it open to every uid, so it is named
        if $out.exit_code != 0 and ($node | path exists) {
            print --stderr $"waydroid: chmod o-rwx ($node) failed: ($out.stderr | str trim)"
        }
    }
}

export def freeform []: nothing -> nothing {
    assert ($FREEFORM | all { $in =~ '^\w+$' }) $"freeform: android's shell would split one of ($FREEFORM)"
    assert equal ($FREEFORM | uniq) $FREEFORM "freeform: a setting is listed twice"
    if (^waydroid shell -- getprop sys.boot_completed | complete | get stdout | str trim) != "1" { return }
    for setting in $FREEFORM {
        let out = ^waydroid shell -- settings put global $setting 1 | complete
        if $out.exit_code != 0 {
            error make {msg: $"waydroid: settings put global ($setting) failed: ($out.stdout)($out.stderr)"}
        }
    }

    mkdir $SYSTEM_STATE
    touch ($SYSTEM_STATE | path join $FREEFORM_STAMP)
}
