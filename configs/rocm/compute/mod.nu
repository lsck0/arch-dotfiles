use module.nu *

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
    {rocm: ($env.FORM_FACTOR? != "wsl" and (gpu-list | any { $in.vendor == "amd" }))}
}

# the rocm builds of llm/ollama's ollama and of heretic-llm's torch; without them llm runs the cpu builds
export def packages [cfg: record]: nothing -> record {
    {pacman: (if $cfg.rocm == true { [ollama-rocm python-pytorch-opt-rocm] } else { [] })}
}

export def system [cfg: record] {
    if $cfg.rocm != true { return [] }
    [(group-admins render) (group-admins video)]
}
