use std/assert
use module.nu *
export use ../boot/scripts/boot.nu [cmdline-set cmdline-unset]
use ../boot/scripts/boot.nu [KERNEL_HEADERS hooks-read hooks-write hooks-insert]
use scripts/gen-fancontrol.nu [BOARD BOARD_NAME_FILE CONFIG]

export const meta = {
    packages: {
        # the gpu's userspace drivers are desktop/graphics'
        native: [alsa-firmware bolt jolt linux-firmware linux-tools-meta lm_sensors scx-scheds sof-firmware wireless-regdb]
    }
    native_only: [system]
}

export const options = {
    nvidia_driver: {
        type: string?
        default: null
        doc: "NVIDIA driver branch: open (Turing on), 580xx (Maxwell to Volta), 470xx (Kepler), none (nouveau)"
        label: "NVIDIA driver"
        choices: [open 580xx 470xx none]
    }
    nvme_apst_max_latency_us: {
        type: int?
        default: null
        min: 0
        doc: ("Deepest NVMe power state the drive may enter, by its entry plus exit latency in microseconds; null is "
            + "the kernel's 100000, 0 turns APST off. Lower it for a drive whose controller drops off the bus in its "
            + "deepest state (sysfs state dead, the root remounted read-only)")
        label: "NVMe power-saving latency"
        apply: reboot
    }
}

const APST_KEY = "nvme_core.default_ps_max_latency_us"

const NVIDIA_TURING = 0x1e00
const NVIDIA_MAXWELL = 0x1340
const NVIDIA_KEPLER = 0x0fc0
# Fermi/Tesla ids above the Kepler cutoff: no packaged branch drives them; nvidia_driver overrides a wrong guess
const NVIDIA_PRE_KEPLER = [[from to]; [0x1040 0x10ff] [0x1140 0x117f] [0x1200 0x127f]]
const NVIDIA_PACKAGES = {
    open: [nvidia-open-dkms nvidia-utils lib32-nvidia-utils]
    580xx: [nvidia-580xx-dkms nvidia-580xx-utils lib32-nvidia-580xx-utils]
    470xx: [nvidia-470xx-dkms nvidia-470xx-utils lib32-nvidia-470xx-utils]
}

export def detect [cfg: record]: nothing -> record {
    let gpu = gpu-list | where vendor == nvidia | get --optional 0

    let id = if $gpu == null { 0 } else {
        open --raw $"/sys/class/drm/card($gpu.index)/device/device" | str trim | into int
    }

    let driver = nvidia-driver-for $id
    assert ($driver in $options.nvidia_driver.choices) $"hardware: detected ($driver), which the option does not take"
    {nvidia_driver: $driver}
}

export def nvidia-driver-for [id: int]: nothing -> string {
    assert ($id >= 0) $"nvidia-driver-for: device id ($id)"
    # the arms below fall through from the newest cutoff to the oldest
    assert ($NVIDIA_TURING > $NVIDIA_MAXWELL) "nvidia-driver-for: Turing's cutoff is not above Maxwell's"
    assert ($NVIDIA_MAXWELL > $NVIDIA_KEPLER) "nvidia-driver-for: Maxwell's cutoff is not above Kepler's"
    assert ($NVIDIA_PRE_KEPLER | all { $in.from <= $in.to }) "nvidia-driver-for: a reversed id range matches no card"
    match $id {
        _ if ($NVIDIA_PRE_KEPLER | any { $id >= $in.from and $id <= $in.to }) => "none"
        _ if $id >= $NVIDIA_TURING => "open"
        _ if $id >= $NVIDIA_MAXWELL => "580xx"
        _ if $id >= $NVIDIA_KEPLER => "470xx"
        _ => "none"
    }
}

export def packages [cfg: record]: nothing -> record {
    let branches = $options.nvidia_driver.choices | where $it != none
    assert equal ($NVIDIA_PACKAGES | columns) $branches "hardware: a driver choice installs nothing"
    assert ($NVIDIA_PACKAGES | values | all { $in | any { str ends-with "-dkms" } }) "hardware: a branch without its kernel module"
    let driver = $NVIDIA_PACKAGES | get --optional ($cfg.nvidia_driver | default none)
    {native: (if $driver == null { [] } else { $driver ++ $KERNEL_HEADERS })}
}

export def system [cfg: record] {
    let nvidia = if ($cfg.nvidia_driver | default none) == none {
        [(step cmdline-unset nvidia_drm.modeset) (step kms-restore)]
    } else {
        [(step cmdline-set nvidia_drm.modeset=1) (step kms-drop)]
    }

    let apst = $cfg.nvme_apst_max_latency_us
    assert ($apst == null or $apst >= 0) $"hardware: an NVMe latency of ($apst)"
    assert ($APST_KEY !~ '=') $"hardware: ($APST_KEY) is a token, unset would never find it"
    let apst_step = if $apst == null { step cmdline-unset $APST_KEY } else { step cmdline-set $"($APST_KEY)=($apst)" }
    # gen-fancontrol runs before udev loads them: without either it leaves the fans to the BIOS
    assert equal (file-lines config/fancontrol-modules-load.conf) [it87 k10temp] "hardware: a sensor gen-fancontrol reads is not loaded at boot"
    let powercap_restart = unit-restart powercap-watts.service
    let scx_supported = ("/sys/kernel/sched_ext" | path exists) and (command-exists scx_lavd)

    [
        $nvidia
        $apst_step
        # tolerant, unlike udev-reload: a failed trigger never fails the apply
        (udev-rules config/60-ioschedulers.rules --then [sh -c "udevadm control --reload; udevadm trigger --subsystem-match=block; true"])
        (file-copy scripts/powercap-watts.sh /usr/local/bin/powercap-watts --mode 755 --then $powercap_restart)
        (unit-file services/powercap-watts.service --enable --now --then $powercap_restart)
        # intel_rapl_msr can load after the unit's condition skipped it; the device pulls the unit in once it appears
        (udev-rules config/99-powercap-watts.rules)
        # laptop only: lavd ignores cgroup cpu.weight, which the desktop needs for session.slice (base/oomd);
        # not unit-restart: a failed attach falls back to eevdf and the next boot retries, so it must not fail the run
        (if $env.FORM_FACTOR? == "laptop" and $scx_supported {
            unit-file services/scx-lavd.service --enable --now --then [sh -c "systemctl restart scx-lavd.service || true"]
        })
        # the fan curve of the one desktop board gen-fancontrol knows
        (if $env.FORM_FACTOR? == "desktop" and (file-trim $BOARD_NAME_FILE) == $BOARD {[
            # both sensors before fancontrol-gen (After=systemd-modules-load): k10temp's udev coldplug may come later
            (file-copy config/fancontrol-modules-load.conf /etc/modules-load.d/fancontrol.conf)
            (file-copy config/it87-modprobe.conf /etc/modprobe.d/it87.conf)
            # it only loads what sensors-detect wrote, which never runs here; modules-load has it87
            (unit-disable lm_sensors.service)
            (step fancontrol-preserve)
            (file-copy scripts/gen-fancontrol.nu /usr/local/bin/gen-fancontrol --mode 755)
            (dropin fancontrol.service services/fancontrol-regen.conf --name regen.conf)
            (unit-file services/fancontrol-gen.service --enable)
            (unit-enable fancontrol.service --now)
        ]})
    ]
}

# The /etc/fancontrol from before gen-fancontrol took it over, kept under preserved/.
export def fancontrol-preserve []: nothing -> nothing {
    assert ($CONFIG | str starts-with "/etc/") $"fancontrol-preserve: ($CONFIG) is not the machine's config"
    preserve-once $CONFIG
}

# Drops kms from the hooks: it would put nouveau in the initramfs, claiming the gpu before nvidia loads.
export def kms-drop []: nothing -> nothing {
    let hooks = hooks-read | where $it != kms
    assert ("nouveau" not-in $hooks) "kms-drop: a hook of its own still puts nouveau in the initramfs"
    hooks-write $hooks
}

# Restores kms (inverse of kms-drop) so a box moved off nvidia gets early KMS back for the boot console.
export def kms-restore []: nothing -> nothing {
    let hooks = hooks-read
    if kms in $hooks { return }

    let anchor = [modconf udev base] | where $it in $hooks | get --optional 0
    if $anchor == null { error make {msg: "hardware: HOOKS has no modconf/udev/base to insert kms after"} }

    let placed = hooks-insert $hooks kms $anchor --after
    assert equal ($placed | first) ($hooks | first) $"kms-restore: kms before the image's first hook: ($placed | str join ' ')"
    hooks-write $placed
}
