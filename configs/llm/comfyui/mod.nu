use module.nu *
use ../../base/nftables/mod.nu [devtools-guard]
use ../vllm/mod.nu [WAIT_READY_SCRIPT]
use scripts/comfy-gen.nu [COMFYUI_PORT]

export const meta = {deps: [base/essentials], packages: {pacman: [uv]}, native_only: [link]}

const COMFYUI_URL = "https://github.com/comfyanonymous/ComfyUI"
# v0.44.2, 2026-11-06; pyproject.toml carries this tag's requirements.txt, bump both together
const COMFYUI_COMMIT = "e6515b16ed360b01bd6548bffaca193f88f181fb"
# 12 GiB holds one model at a time beside the desktop; smaller cards stay without
const VRAM_MIN = 12GiB
const HF = "https://huggingface.co"
# sha256 is the lfs one (huggingface.co/api/models/<repo>/tree/<commit>); dir is where the bundled templates look
const MODELS = [
    # text to image, Apache-2.0, 2026-10-28; the fp8 checkpoint carries clip, t5 and the vae
    {repo: "Comfy-Org/Flux-1-Schnell", commit: d31e04067066d92c55ece2b01748dcc337725d7a, file: flux1-schnell-fp8.safetensors
        dir: checkpoints, sha256: ead426278b49030e9da5df862994f25ce94ab2ee4df38b556ddddb3db093bf72}
    # image to 3d mesh (glb), 2026-10-28; tencent-hunyuan-community license, which excludes the EU, UK and South Korea
    {repo: "Comfy-Org/Hunyuan-3D-2.1", commit: d28dcff0eb85a3740955e24cb1d53def66591278, file: hunyuan_3d_v2.1.safetensors
        dir: checkpoints, sha256: 5f21e98a6cb99b13b5e224abaee33929570fff7af2b6a0060001559a04ba9d72}
]
const MODELS_TIMEOUT = 3hr
# the editor and api have no auth: fw-devtools (base/nftables) keeps every uid but the desktop owners off both ports;
# the proxy between them is the owner's own user service
const BACKEND_PORT = 8189
# how long the proxy stays up when comfyui did not start, refusing clients until the next request retries
const PROXY_IDLE_DOWN = "10s"

export const options = {
    idle_min: {
        type: int
        default: 10
        doc: "Idle minutes after the last editor tab or request before ComfyUI stops"
        label: "Idle stop (min)"
        min: 1
        max: 1440
    }
}

def root []: nothing -> path { xdg data comfyui }

def gpu-fits []: nothing -> bool { gpu-list | any {|g| $g.vendor == amd and $g.vram >= $VRAM_MIN } }

export def link [cfg: record] {
    if not (gpu-fits) { return [] }
    let root = root
    let src = $root | path join src

    let values = {
        PYTHON: ($root | path join venv bin python), SRC: $src, BASE: $root
        OUTPUT: ($nu.home-dir | path join pictures comfyui), WAIT_READY: ($root | path join unit-wait-ready.nu)
        IDLE_MIN: $cfg.idle_min, IDLE_DOWN: $PROXY_IDLE_DOWN, PORT: $COMFYUI_PORT, BACKEND_PORT: $BACKEND_PORT
    }

    [
        (fetch-git $COMFYUI_URL $COMFYUI_COMMIT $src)
        (step venv --network --timeout 60min --requires ($src | path join main.py) --creates $values.PYTHON
            --key (venv-key))
        (step models --network --timeout $MODELS_TIMEOUT --key ($MODELS | get sha256 | str join " "))
        (file-copy $WAIT_READY_SCRIPT $values.WAIT_READY --mode 755)
        # the unit sees none of $HOME but its own tree and this dir, so it cannot make it itself
        (exec comfyui-output [mkdir -p $values.OUTPUT] --creates $values.OUTPUT)
        (unit-file services/comfyui.service --values $values --then [
            # try-restart: a restart would start it outside the socket, holding vram with no idle exit
            systemctl --user try-restart comfyui.service
        ])
        (unit-file services/comfyui-proxy.service --values $values)
        (unit-file services/comfyui.socket --values $values --enable --now)
        (link-commands scripts/comfy-gen.nu)
    ]
}

export def system [cfg: record] {
    if not (gpu-fits) { return [] }
    devtools-guard comfyui $COMFYUI_PORT --backend $BACKEND_PORT
}

# Everything the venv is built from.
def venv-key []: nothing -> string {
    [$COMFYUI_COMMIT (open --raw scripts/pyproject.toml | hash sha256) (open --raw scripts/uv.lock | hash sha256)] | str join " "
}

# The venv from uv.lock, exactly: --locked refuses a lock out of date with pyproject.toml, --exact drops strays.
export def venv []: nothing -> nothing {
    let root = root
    with-env {UV_PROJECT_ENVIRONMENT: ($root | path join venv), UV_PYTHON_INSTALL_DIR: ($root | path join python)} {
        ^uv sync --locked --exact --no-install-project --project ($env.PWD | path join scripts)
    }
}

# Each pinned model once: curl resumes a .part, which takes the real name only once its sha256 matches.
export def models []: nothing -> nothing {
    let dir = root | path join models
    for m in $MODELS {
        let dest = $dir | path join $m.dir $m.file
        if ($dest | path exists) and (^sha256sum $dest | split row " " | first) == $m.sha256 { continue }
        mkdir ($dest | path dirname)
        # named by the pin, so a partial download of an earlier pin is never resumed into this one
        let part = $"($dest).($m.sha256).part"
        let url = $"($HF)/($m.repo)/resolve/($m.commit)/($m.file)"

        # not fetch-file: its cache would hold a second copy of each multi-GB checkpoint; --speed-limit fails a stall, which curl alone would wait out
        ^curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors --speed-limit 1024 --speed-time 60 -C - -o $part $url
        let got = ^sha256sum $part | split row " " | first

        if $got != $m.sha256 {
            rm --force $part
            error make {msg: $"comfyui: ($url) is ($got), pinned ($m.sha256); removed"}
        }

        mv --force $part $dest
    }
}
