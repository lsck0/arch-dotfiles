use std/assert
use module.nu *

export const meta = {packages: {pacman: [android-ndk jdk21-openjdk samloader-rs]}}

export const options = {
    avd: {
        type: string
        default: "nya35"
        doc: "Name of the emulator image made from the system image; empty makes none"
        label: "Emulator AVD"
        apply: relink
        scope: user
    }
    avd_device: {
        type: string
        default: "pixel_6"
        doc: "Hardware profile of a new emulator image (avdmanager list device)"
        label: "Emulator device"
        scope: user
    }
}

const JAVA_HOME = "/usr/lib/jvm/java-21-openjdk"
# 22.0, the last with the java sdkmanager: 23.0's is a shim fetching an unpinned android-cli from a floating url
const CMDLINE_TOOLS_URL = "https://dl.google.com/android/repository/commandlinetools-linux-15859902_latest.zip"
const CMDLINE_TOOLS_SHA256 = "4e4c464f145a7512b57d088ac6c278c03c9eea610886b35a5e0804e74eedf583" # published 2026-07-15
# off home under lockdown-tor, tor-router carries everything, and dl.google.com answers tor exits with 404
const TOR_ROUTER = "tor-router.service"
const SYSTEM_IMAGE = "system-images;android-35;google_apis;x86_64"
const SYSTEM_IMAGE_FILE = "system-images/android-35/google_apis/x86_64/system.img"

# 73-seat-late.rules acts on the uaccess tag: a rules file sorting after it gives no seat access
const SEAT_RULES_PRIORITY = 73

const PACKAGES = [
    [package created];
    [platform-tools platform-tools/adb]
    ["build-tools;35.0.1" build-tools/35.0.1/apksigner]
    ["platforms;android-35" platforms/android-35/android.jar]
    [emulator emulator/emulator]
    [$SYSTEM_IMAGE $SYSTEM_IMAGE_FILE]
]

export def link [cfg: record] {
    let sdk = xdg data android-sdk
    let tools = $sdk | path join cmdline-tools latest
    let sdkmanager = $tools | path join bin sdkmanager
    # the sdk tools want a jdk; the android dirs come from app-dirs.conf, which the user layer loads
    let env_vars = if ($JAVA_HOME | path exists) { [$"JAVA_HOME=($JAVA_HOME)"] } else { [] }
    let tor = unit-active $TOR_ROUTER

    let created = $PACKAGES | get created
    let jdk = $JAVA_HOME | parse --regex 'java-(?<major>\d+)' | get 0.major
    assert ($created | all {|file| not ($file | str starts-with "/") }) $"android: a marker outside the sdk: ($created | str join ' ')"
    assert equal ($created | uniq) $created "android: two packages share a marker, the second never installs"
    (assert ($SYSTEM_IMAGE_FILE | str starts-with ($SYSTEM_IMAGE | str replace --all ";" "/"))
        $"android: ($SYSTEM_IMAGE_FILE) is not of ($SYSTEM_IMAGE)")
    assert ($"jdk($jdk)-openjdk" in $meta.packages.pacman) $"android: ($JAVA_HOME) is not of the jdk this module installs"

    if $tor { log-note "android: the sdk downloads wait for a network off tor, dl.google.com refuses tor exits" }

    [
        # adb and the emulator
        (env-path-append android ($sdk | path join platform-tools) ($sdk | path join emulator))
        (if not $tor {
            [
                (fetch-file $CMDLINE_TOOLS_URL $CMDLINE_TOOLS_SHA256 $tools --extract cmdline-tools)
                ($PACKAGES | each {|p|
                    (exec $"sdkmanager ($p.package)"
                        [env ...$env_vars sh -c $'yes | "$0" --licenses >/dev/null; "$0" --install "$1"' $sdkmanager $p.package]
                        --creates ($sdk | path join $p.created) --requires $sdkmanager --network)
                })
            ]
        } else {
            # pending, so the module is planned again off tor even with no avd waiting on the downloads
            step tor-wait
        })
        (if ($cfg.avd | is-not-empty) {
            # the image is sdkmanager's download: offline or failed, the avd waits for it instead of failing on it
            let avdmanager = $tools | path join bin avdmanager
            let create = 'echo no | "$0" create avd --name "$1" --package "$2" --device "$3"'
            (exec $"avd ($cfg.avd)" [env ...$env_vars sh -c $create $avdmanager $cfg.avd $SYSTEM_IMAGE $cfg.avd_device]
                --creates (xdg data android avd $"($cfg.avd).avd") --requires ($sdk | path join $SYSTEM_IMAGE_FILE)
                --undo [$avdmanager delete avd --name $cfg.avd])
        })
    ]
}

# Pending while tor-router carries the traffic: dl.google.com refuses tor exits.
export def tor-wait []: nothing -> nothing {
    print "dl.google.com refuses tor exits"
    exit $EXIT_PENDING
}

# Seat access to Samsung phones for samloader in Download mode and adb when booted, without root or a group.
export def system [cfg: record] {
    let rules = "config/71-samsung.rules"
    let vendor = "04e8"
    let priority = $rules | path basename | split row "-" | first | into int
    assert ($priority < $SEAT_RULES_PRIORITY) $"android: ($rules) sorts after ($SEAT_RULES_PRIORITY)-seat-late.rules"
    assert (open --raw $rules | str contains $'ATTR{idVendor}=="($vendor)"') $"android: ($rules) has no rule for the vendor ($vendor) it triggers"

    # a phone already plugged in gets no add event
    udev-rules $rules --action=change $"--attr-match=idVendor=($vendor)"
}
