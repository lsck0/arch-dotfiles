use module.nu *

# rocminfo decides whether vllm is set up: an input, so ROCm arriving later re-plans it
export const meta = {deps: [base/essentials rocm/compute], packages: {pacman: [uv]}, inputs: [/opt/rocm/bin/rocminfo]}

export const options = {
    model: {
        type: string
        default: "RogerS-01/Josiefied-Qwen3-8B-abliterated-v1-AWQ"
        doc: "The hugging face repo vllm serves; an uncensored 4-bit AWQ build of Josiefied-Qwen3-8B-abliterated-v1"
    }
    model_revision: {
        type: string
        default: 0244c2514cc272a603368c0440ff3002143b2336 # committed 2025-08-25
        doc: "The model repo's commit, weights and tokenizer alike; bump from https://huggingface.co/api/models/<model>/revision/main"
    }
    tool_call_parser: {
        type: string
        default: hermes
        doc: "vllm's tool call parser for the model's chat format (hermes for qwen3, gemma4 for gemma 4)"
    }
    reasoning_parser: {
        type: string
        default: qwen3
        doc: "vllm's reasoning parser, which moves the model's thinking out of the reply into reasoning_content"
    }
    gpu_memory_utilization: {
        type: float?
        default: null
        doc: "The share of vram vllm takes; the rest stays for the desktop rendering on the same card"
        label: "GPU memory share"
        min: 0.1
        max: 0.95
    }
    kv_cache_dtype: {
        type: string
        default: fp8
        doc: "fp8 halves the kv cache's vram use but has no native matrix support on RDNA3; auto (bf16) is faster there"
        label: "KV cache dtype"
        choices: [auto fp8]
    }
    context: {
        type: int
        default: 65536
        doc: "The context window vllm serves; Hermes needs 64000. Past 40960, the model config's max_position_embeddings, it switches on YaRN rope scaling"
        label: "Context window"
        min: 4096
        max: 131072
    }
    idle_min: {
        type: int
        default: 5
        doc: "Idle minutes after the last request before vllm stops and frees its vram"
        label: "Idle stop (min)"
        min: 1
        max: 1440
    }
}

const PREFIX = "/opt/vllm"
const RELEASE = "0.34.0"
const ROCM_TAG = "rocm100"
const VERSION = $"($RELEASE)+($ROCM_TAG)"
const OMNI_VERSION = "0.34.0"
# the bare rocm/ index keeps only the newest release; rocm/<release>/<rocm tag>/ keeps the pin resolvable
const WHEELS_URL = $"https://wheels.vllm.ai/rocm/($RELEASE)/($ROCM_TAG)/"
# pins the resolver's view of every transitive dep (torch, transformers, ...) as of this date; bump with VERSION
const EXCLUDE_NEWER = "2026-11-23"
# rocm wheels are cp312 only
const PYTHON_VERSION = "3.12"
const ROCM_BIN = "/opt/rocm/bin"
const DESKTOP_VRAM = 4.5GiB
# DESKTOP_VRAM plus the default 8B AWQ model's weights and kv cache; an apu's carveout reports a few hundred MB
const VRAM_MIN = 12GiB
# Qwen3's trained window, YaRN's base; its config already allows MAX_POSITIONS unscaled
const NATIVE_CONTEXT = 32768
const MAX_POSITIONS = 40960
const SHARE_STEP = 0.05
# written only by system, so a user-layer reader sees whether vllm serves
export const SOCKET_UNIT = "/etc/systemd/system/vllm.socket"
# how long the proxy stays up when vllm did not start, refusing clients until the next request retries
const PROXY_IDLE_DOWN = "10s"
const STUB_SOURCE = "scripts/mpi-cxx-stub.c"
const UV_EXCLUDES = "scripts/uv-excludes.txt"
# the only sdists root may build (rocm: the ROCm wheels' meta package); any new one fails the step by name
const SDIST_ONLY = [openai-whisper rocm]

export def detect [cfg: record]: nothing -> record {
    let gpu = gpu-list | where vendor == amd | get --optional 0
    if $gpu == null or $gpu.vram < $VRAM_MIN { return {gpu_memory_utilization: null} }
    let share = ($gpu.vram - $DESKTOP_VRAM) / $gpu.vram / $SHARE_STEP | math floor | $in * $SHARE_STEP
    {gpu_memory_utilization: ([([$share 0.1] | math max) 0.95] | math min | math round --precision 2)}
}

# Whether vllm listens on 127.0.0.1:8000: system installs nothing without a ROCm GPU and a share.
export def served [cfg: any]: nothing -> bool {
    ($cfg.enable? | default false) and $cfg.gpu_memory_utilization? != null and ($SOCKET_UNIT | path exists)
}

def rocm-gpu []: nothing -> bool {
    let info = try { ^($ROCM_BIN | path join rocminfo) | complete } catch { return false }
    $info.exit_code == 0 and ($info.stdout =~ '(?m)^Agent \d+') and ($info.stdout =~ 'gfx[0-9a-f]{3,}')
}

# vllm's --hf-overrides for a context past MAX_POSITIONS; transformers 5's rope_parameters must carry rope_theta.
def rope-args [cfg: record]: nothing -> string {
    if $cfg.context <= $MAX_POSITIONS { return "" }
    let rope = {
        rope_type: yarn, factor: ($cfg.context / $NATIVE_CONTEXT), original_max_position_embeddings: $NATIVE_CONTEXT
        rope_theta: 1000000
    }
    # max_position_embeddings too: vllm caps max_model_len by it and does not scale it by the factor
    $"--hf-overrides '({max_position_embeddings: $cfg.context, rope_parameters: $rope} | to json --raw)'"
}

export def system [cfg: record] {
    if not (rocm-gpu) or $cfg.gpu_memory_utilization == null { return [] }
    let share = $cfg.gpu_memory_utilization | into string --decimals 2
    let gpu = gpu-list | where vendor == amd | get --optional 0
    # address the card by its stable PCI id, not cardN, which depends on probe order across boots
    let device = if $gpu == null { "/nonexistent" } else {
        let pci = $gpu.by_path | path basename | str replace --regex '^pci-(.+)-render$' '$1'
        $"/sys/bus/pci/devices/($pci)"
    }
    let values = {
        MODEL: $cfg.model, MODEL_REVISION: $cfg.model_revision, GPU_MEMORY_UTILIZATION: $share
        TOOL_CALL_PARSER: $cfg.tool_call_parser, REASONING_PARSER: $cfg.reasoning_parser, DEVICE_PATH: $device
        PERF_LEVEL_PATH: ($device | path join power_dpm_force_performance_level)
        KV_CACHE_DTYPE: $cfg.kv_cache_dtype, MAX_MODEL_LEN: $cfg.context, ROPE_ARGS: (rope-args $cfg)
        ROCM_LIBS: (rocm-libs)
    }
    let stamp = venv-stamp
    let python = $PREFIX | path join venv bin python
    [
        (step prefix-own --done=(prefix-root-owned $PREFIX))
        (step venv --network --timeout 60min --creates $python --key ($stamp | hash sha256))
        # at install: a cold download on the first request misses its ready timeout
        (step model-fetch $cfg.model $cfg.model_revision --key $"($cfg.model)@($cfg.model_revision)" --network
            --timeout 90min --requires ($PREFIX | path join venv bin hf))
        (file-copy scripts/unit-wait-ready.nu /usr/local/bin/vllm-wait-ready --mode 755)
        (file-copy scripts/vram-check.nu /usr/local/bin/vllm-vram-check --mode 755)
        (unit-file services/vllm-proxy.service --values {IDLE_MIN: $cfg.idle_min, IDLE_DOWN: $PROXY_IDLE_DOWN})
        (unit-file services/vllm.service --values $values --then [
            systemctl try-restart vllm.service
        ])
        (unit-file services/vllm.socket --enable --now)
    ]
}

# The ROCm wheels' library dirs in the venv, ahead of /opt/rocm for every process vllm starts.
def rocm-libs []: nothing -> string {
    let platlib = $PREFIX | path join venv lib $"python($PYTHON_VERSION)" site-packages
    [_rocm_sdk_core/lib _rocm_sdk_core/lib/host-math/lib _rocm_sdk_core/lib/rocm_sysdeps/lib _rocm_sdk_libraries/lib]
    | each {|dir| $platlib | path join $dir } | str join ":"
}

# Downloads the pinned model into vllm.service's own cache, as its dynamic user, so the service owns the files.
export def model-fetch [model: string, revision: string]: nothing -> nothing {
    (^systemd-run --wait --pipe --collect --quiet --unit vllm-model-fetch
        -p DynamicUser=yes -p User=vllm -p StateDirectory=vllm -p CacheDirectory=vllm
        -p Environment=HOME=/var/lib/vllm -p Environment=XDG_CACHE_HOME=/var/cache/vllm
        -p Environment=HF_HUB_DISABLE_TELEMETRY=1
        ($PREFIX | path join venv bin hf) download $model --revision $revision)
}

# Whether root:root owns dir and everything below it.
export def prefix-root-owned [dir: path]: nothing -> bool {
    if not ($dir | path exists) { return false }
    let found = ^find $dir "(" ! -user root -o ! -group root ")" -print -quit | complete
    $found.exit_code == 0 and ($found.stdout | str trim | is-empty)
}

# Hands the prefix back to root:root, so neither vllm.service's dynamic user nor anyone else rewrites the code it runs.
export def prefix-own []: nothing -> nothing {
    mkdir $PREFIX
    ^chown -R root:root $PREFIX
}

# Everything the venv is built from.
def venv-stamp []: nothing -> string {
    [$VERSION $OMNI_VERSION $WHEELS_URL $EXCLUDE_NEWER $PYTHON_VERSION (open --raw $STUB_SOURCE | hash sha256)
        (open --raw $UV_EXCLUDES | hash sha256)] | to text
}

export def venv []: nothing -> nothing {
    let venv = $PREFIX | path join venv
    # the rocm index has no upload times, so --exclude-newer is pinned off for it alone
    let uv_config = mktemp --tmpdir --suffix .toml
    try {
        $"[[index]]\nname = \"vllm-rocm\"\nurl = \"($WHEELS_URL)\"\nexclude-newer = false\n" | save --force $uv_config
        with-env {UV_PYTHON_INSTALL_DIR: ($PREFIX | path join python)} {
            ^uv venv --allow-existing --python $PYTHON_VERSION $venv
            # --excludes: mooncake's bundled glog clashes with the system's and aborts the import
            (^uv pip install --only-binary ":all:" ...($SDIST_ONLY | each {|p| [--no-binary $p] } | flatten) --python $venv --config-file $uv_config
                --exclude-newer $EXCLUDE_NEWER --excludes $UV_EXCLUDES $"vllm==($VERSION)" $"vllm-omni==($OMNI_VERSION)")
            ^uv pip uninstall --python $venv -r $UV_EXCLUDES
        }
        rm --force $uv_config
    } catch {|e| rm --force $uv_config; error make $e }
    # torch's RUNPATH is $ORIGIN, so the libmpi_cxx stub goes beside it; the path is built, so root runs no venv code
    let platlib = $venv | path join lib $"python($PYTHON_VERSION)" site-packages
    let build = mktemp --directory
    try {
        let stub = $build | path join libmpi_cxx.so.40
        ^cc -shared -fPIC -O2 -Wall -Werror -Wl,-soname,libmpi_cxx.so.40 -o $stub $STUB_SOURCE
        ^install -m755 $stub ($platlib | path join torch lib libmpi_cxx.so.40)
        rm --recursive $build
    } catch {|e| rm --recursive --force $build; error make $e }
}
