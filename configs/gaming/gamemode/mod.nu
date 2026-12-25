use module.nu *
use std/assert

export const meta = {packages: {pacman: [gamemode lib32-gamemode]}}

export const options = {
    gpu_device: {
        type: int?
        default: null
        doc: "The amd or nvidia /dev/dri/cardN gamemode tunes in a game; none or another vendor's leaves the gpu alone"
        label: "GPU card"
    }
    amd_performance_level: {
        type: string?
        default: null
        doc: "The amdgpu power_dpm_force_performance_level during a game; high holds the clocks up, wasteful on battery"
        label: "AMD performance level"
        choices: [auto high]
    }
    renice: {
        type: int
        default: 10
        doc: "Niceness gamemode lowers a game by, gamemode.ini renice"
        label: "Renice"
        min: 0
        max: 20
    }
    pin_cores: {
        type: bool
        default: true
        doc: "Pin a game to the cores with the largest l3 (an x3d's v-cache ccd)"
        label: "Pin cores"
    }
}

export def detect [cfg: record]: nothing -> record {
    let gpu = gpu-list | where vendor in [amd nvidia] | get --optional 0
    let found = {
        gpu_device: $gpu.index?
        amd_performance_level: (if $gpu.vendor? == "amd" and $env.FORM_FACTOR? == "desktop" { "high" } else { "auto" })
    }

    assert ($found.amd_performance_level in $options.amd_performance_level.choices) $"detect: ($found.amd_performance_level)"
    assert ($gpu.vendor? in [null amd nvidia]) $"detect: gamemode cannot tune ($gpu.vendor?)"
    $found
}

# gamemoded reads [gpu] only from root-owned files: from ~/.config it drops every key as "unsafe config files"
export def gpu-section [device: any, vendor: any, level: any]: nothing -> string {
    assert ($level in [null ...$options.amd_performance_level.choices]) $"gpu-section: no level ($level)"
    # gpuclockctl knows only these: on an intel card it fails each game start ("unsupported GPU vendor 0x8086")
    if $device == null or $vendor not-in [amd nvidia] { return "" }
    let amd = if $vendor == "amd" and $level != null { $"amd_performance_level=($level)\n" } else { "" }
    let section = $"[gpu]\napply_gpu_optimisations=accept-responsibility\ngpu_device=($device)\n($amd)"
    assert ($section | str ends-with "\n") "gpu-section: the last key would have no line of its own"
    assert ($vendor == amd or "amd_" not-in $section) $"gpu-section: an amd key for ($vendor)"
    $section
}

export def link [cfg: record] {
    # RLIMIT_NICE's range: gamemoded refuses to renice outside it
    assert ($cfg.renice >= 0) $"link: renice ($cfg.renice)"
    assert ($cfg.renice <= 20) $"link: renice ($cfg.renice)"
    [
        (file-render config/gamemode.ini (xdg config gamemode.ini) {
            RENICE: $cfg.renice, PIN_CORES: (if $cfg.pin_cores { "yes" } else { "no" })
        })
        (link-commands scripts/gamemode-hook.nu)
    ]
}

export def system [cfg: record] {
    let vendor = gpu-list | where index == $cfg.gpu_device | get --optional 0.vendor
    let gpu = gpu-section $cfg.gpu_device $vendor $cfg.amd_performance_level

    assert ($gpu == "" or ($gpu | str starts-with "[gpu]\n")) $"system: /etc/gamemode.ini would start with ($gpu)"
    [
        (if $gpu != "" { file-text /etc/gamemode.ini $gpu })
        (file-copy scripts/split-lock-mitigate.nu /usr/local/bin/split-lock-mitigate --mode 755)
        (polkit-rules config/49-gamemode-services.rules)
        (group-admins gamemode)
    ]
}
