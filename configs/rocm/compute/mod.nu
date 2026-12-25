use module.nu *
use std/assert

export const meta = {inputs: [/etc/group]}

export const options = {
    rocm: {
        type: bool?
        default: null
        doc: "Install ROCm (several GB) and grant the render and video groups; detected: an AMD GPU outside WSL"
        label: "ROCm"
    }
}

export def detect [cfg: record]: nothing -> record {
    let found = {rocm: ($env.FORM_FACTOR? != "wsl" and (gpu-list | any { $in.vendor == "amd" }))}
    assert ($env.FORM_FACTOR? != wsl or not $found.rocm) "detect: wsl has no amdgpu device"
    assert equal ($found | columns) ($options | columns) "detect: an option keeps its default"
    $found
}

# the rocm builds of llm/ollama's ollama and of heretic-llm's torch; without them llm runs the cpu builds
export def packages [cfg: record]: nothing -> record {
    let wanted = {pacman: (if $cfg.rocm == true { [ollama-rocm python-pytorch-opt-rocm] } else { [] })}
    assert ($wanted.pacman | all { str contains rocm }) $"packages: a cpu build in ($wanted.pacman)"
    assert ($cfg.rocm == true or ($wanted.pacman | is-empty)) "packages: several GB for a machine without rocm"
    $wanted
}

export def system [cfg: record] {
    if $cfg.rocm != true { return [] }
    let groups = [(group-admins render) (group-admins video)]
    assert equal ($groups.target | uniq) $groups.target "system: one group's file would replace the other's"
    assert ($groups | all { $in.content | is-not-empty }) "system: a group without a line gives no gpu access"
    $groups
}
