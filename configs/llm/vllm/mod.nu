use module.nu *
use std/assert
use ../../base/nftables/mod.nu [devtools-guard]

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
        doc: ("The context window vllm serves; Hermes needs 64000. Past 40960, the model config's "
            + "max_position_embeddings, it switches on YaRN rope scaling")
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
# the proxy socket's port (services/vllm.socket), the one every client uses
export const VLLM_PORT = 8000
# vllm serve's own port behind the proxy
const BACKEND_PORT = 8001
# also copied for llm/comfyui's unit, which waits on its backend the same way
export const WAIT_READY_SCRIPT = path self scripts/unit-wait-ready.nu
# written only by system, so a user-layer reader sees whether vllm serves
export const SOCKET_UNIT = "/etc/systemd/system/vllm.socket"
# how long the proxy stays up when vllm did not start, refusing clients until the next request retries
const PROXY_IDLE_DOWN = "10s"
const STUB_SOURCE = "scripts/mpi-cxx-stub.c"
const UV_EXCLUDES = "scripts/uv-excludes.txt"
# the only sdists the build may build (rocm: the ROCm wheels' meta package); any new one fails the step by name
const SDIST_ONLY = [openai-whisper rocm]
# what vllm takes from the rocm index, the only names it may: the index is explicit, so it shadows nothing else
const ROCM_PACKAGES = [
    vllm torch torchvision torchaudio triton amd-aiter amdsmi flash-attn rocm rocm-bootstrap rocm-sdk-core
    rocm-sdk-libraries amd-torch-device-gfx110x amd-torch-device-gfx115x amd-torch-device-gfx12-0
]
# the gpu targets vllm's wheels pull a torch, torchvision and rocm sdk device package for
const ROCM_TARGETS = [gfx90a gfx942 gfx950 gfx1100 gfx1101 gfx1150 gfx1151 gfx1200 gfx1201]
# the build's dir, owned by BUILD_USER and bound over PREFIX in its sandbox so every baked-in path is already final;
# not a DynamicUser StateDirectory: systemd stores that as nobody on disk and maps it only at its own mount
const STAGE = "/var/lib/vllm-build"
const BUILD_USER = "vllm-build"
const BUILD_SYSUSERS = "/etc/sysusers.d/vllm-build.conf"
const BUILD_SYSUSERS_LINE = "u vllm-build - \"vllm venv build\" - -"

export def detect [cfg: record]: nothing -> record {
    let gpu = gpu-list | where vendor == amd | get --optional 0
    if $gpu == null or $gpu.vram < $VRAM_MIN { return {gpu_memory_utilization: null} }
    let share = ($gpu.vram - $DESKTOP_VRAM) / $gpu.vram / $SHARE_STEP | math floor | $in * $SHARE_STEP
    let found = {gpu_memory_utilization: ([([$share 0.1] | math max) 0.95] | math min | math round --precision 2)}
    assert ($found.gpu_memory_utilization >= $options.gpu_memory_utilization.min) $"detect: ($found.gpu_memory_utilization)"
    assert ($found.gpu_memory_utilization <= $options.gpu_memory_utilization.max) $"detect: ($found.gpu_memory_utilization)"
    $found
}

# Whether vllm listens on VLLM_PORT: system installs nothing without a ROCm GPU and a share.
export def served [cfg: any]: nothing -> bool {
    ($cfg.enable? | default false) and $cfg.gpu_memory_utilization? != null and ($SOCKET_UNIT | path exists)
}

def rocm-gpu []: nothing -> bool {
    assert ($ROCM_BIN | path join rocminfo | $in in $meta.inputs) $"rocm-gpu: ROCm arriving in ($ROCM_BIN) would not re-plan vllm"
    let info = try { ^($ROCM_BIN | path join rocminfo) | complete } catch { return false }
    $info.exit_code == 0 and ($info.stdout =~ '(?m)^Agent \d+') and ($info.stdout =~ 'gfx[0-9a-f]{3,}')
}

# vllm's --hf-overrides for a context past MAX_POSITIONS; transformers 5's rope_parameters must carry rope_theta.
def rope-args [cfg: record]: nothing -> string {
    assert ($NATIVE_CONTEXT < $MAX_POSITIONS) "rope-args: a context the model takes unscaled would be scaled"
    if $cfg.context <= $MAX_POSITIONS { return "" }
    let rope = {
        rope_type: yarn, factor: ($cfg.context / $NATIVE_CONTEXT), original_max_position_embeddings: $NATIVE_CONTEXT
        rope_theta: 1000000
    }
    assert ($rope.factor > 1) $"rope-args: a factor of ($rope.factor) shrinks the context"
    # max_position_embeddings too: vllm caps max_model_len by it and does not scale it by the factor
    $"--hf-overrides '({max_position_embeddings: $cfg.context, rope_parameters: $rope} | to json --raw)'"
}

export def system [cfg: record] {
    if not (rocm-gpu) or $cfg.gpu_memory_utilization == null { return [] }
    assert ($BACKEND_PORT != $VLLM_PORT) $"system: the proxy would connect to itself on ($BACKEND_PORT)"
    assert ($cfg.context >= $options.context.min) $"system: context ($cfg.context)"
    let share = $cfg.gpu_memory_utilization | into string --decimals 2
    # vllm-vram-check and the unit read it as a fraction, 0.50
    assert ($share =~ '^0\.\d\d$') $"system: a vram share of ($share)"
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
        ROCM_LIBS: (rocm-libs), BACKEND_PORT: $BACKEND_PORT
    }

    let stamp = venv-stamp
    let python = $PREFIX | path join venv bin python

    let decls = [
        (step prefix-own --done=(prefix-root-owned $PREFIX))
        (file-text $BUILD_SYSUSERS $"($BUILD_SYSUSERS_LINE)\n")
        (step venv --network --timeout 60min --creates $python --key ($stamp | hash sha256))
        # at install: a cold download on the first request misses its ready timeout
        (step model-fetch $cfg.model $cfg.model_revision --key $"($cfg.model)@($cfg.model_revision)" --network
            --timeout 90min --requires ($PREFIX | path join venv bin hf))
        (file-copy $WAIT_READY_SCRIPT /usr/local/bin/vllm-wait-ready --mode 755)
        (file-copy scripts/vram-check.nu /usr/local/bin/vllm-vram-check --mode 755)
        (unit-file services/vllm-proxy.service --values {
            IDLE_MIN: $cfg.idle_min, IDLE_DOWN: $PROXY_IDLE_DOWN, PORT: $VLLM_PORT, BACKEND_PORT: $BACKEND_PORT
        })
        (unit-file services/vllm.service --values $values --then [systemctl try-restart vllm.service])
        (unit-sandbox vllm-proxy.service)
        (unit-sandbox vllm.service --then [systemctl try-restart vllm.service])
        (unit-file services/vllm.socket --values {PORT: $VLLM_PORT} --enable --now)
        # the proxy's port only: it is a DynamicUser, so BACKEND_PORT cannot name it as --backend-user
        (devtools-guard vllm $VLLM_PORT)
    ]

    let files = $decls | decls-flatten | where kind == file
    assert ($files | all { $in.content == null or $in.content !~ '@[A-Z_]+@' }) "system: a unit keeps a placeholder"
    assert equal ($files.target | uniq) $files.target "system: two declarations write one file"
    $decls
}

# The ROCm wheels' library dirs in the venv, ahead of /opt/rocm for every process vllm starts.
def rocm-libs []: nothing -> string {
    let platlib = $PREFIX | path join venv lib $"python($PYTHON_VERSION)" site-packages
    let libs = [_rocm_sdk_core/lib _rocm_sdk_core/lib/host-math/lib _rocm_sdk_core/lib/rocm_sysdeps/lib _rocm_sdk_libraries/lib]
        | each {|dir| $platlib | path join $dir } | str join ":"

    assert equal ($libs | split row ":" | uniq | length) 4 $"rocm-libs: ($libs) is not one dir per entry"
    assert ($libs | split row ":" | all { str starts-with "/" }) $"rocm-libs: ($libs) would load from the working dir"
    $libs
}

# Downloads the pinned model into vllm.service's own cache, as its dynamic user, so the service owns the files.
export def model-fetch [model: string, revision: string]: nothing -> nothing {
    assert ($PREFIX | path join venv bin hf | path exists) $"model-fetch: ran before the venv in ($PREFIX)"
    (^systemd-run --wait --pipe --collect --quiet --unit vllm-model-fetch
        -p DynamicUser=yes -p User=vllm -p StateDirectory=vllm -p CacheDirectory=vllm
        -p Environment=HOME=/var/lib/vllm -p Environment=XDG_CACHE_HOME=/var/cache/vllm
        -p Environment=HF_HUB_DISABLE_TELEMETRY=1
        ($PREFIX | path join venv bin hf) download $model --revision $revision)
}

export def prefix-root-owned [dir: path]: nothing -> bool {
    assert ($dir | str starts-with "/") $"prefix-root-owned: ($dir) depends on the working dir"
    if not ($dir | path exists) { return false }
    let found = ^find $dir "(" ! -user root -o ! -group root ")" -print -quit | complete
    $found.exit_code == 0 and ($found.stdout | str trim | is-empty)
}

# Hands the prefix back to root:root, so neither vllm.service's dynamic user nor anyone else rewrites the code it runs.
export def prefix-own []: nothing -> nothing {
    assert ($PREFIX =~ '^/opt/[^/]+$') $"prefix-own: ($PREFIX) is no dir of vllm's own to chown whole"
    mkdir $PREFIX
    ^chown -R root:root $PREFIX
    assert (prefix-root-owned $PREFIX) $"prefix-own: ($PREFIX) still holds a file another uid may write"
}

# Everything the venv is built from.
def venv-stamp []: nothing -> string {
    assert ($EXCLUDE_NEWER =~ '^\d{4}-\d{2}-\d{2}$') $"venv-stamp: ($EXCLUDE_NEWER) is no date"
    [(venv-project) $EXCLUDE_NEWER (open --raw $STUB_SOURCE | hash sha256) (open --raw $UV_EXCLUDES | hash sha256)]
    | to text
}

# The requirements uv resolves: sources only apply to direct dependencies, so every rocm-index package is one.
export def venv-project []: nothing -> string {
    let devices = [amd-torch-device amd-torchvision-device rocm-sdk-device]
    let rocm = $ROCM_PACKAGES | append ($devices | each {|d| $ROCM_TARGETS | each {|t| $"($d)-($t)" } } | flatten)
    let pins = [$"vllm==($VERSION)" $"vllm-omni==($OMNI_VERSION)"]
    assert ($rocm | where $it == vllm | is-not-empty) "venv-project: vllm would come from pypi, built for cuda"
    assert equal ($rocm | uniq) $rocm "venv-project: a package of the rocm index is listed twice"
    assert ($WHEELS_URL | str ends-with $"/($RELEASE)/($ROCM_TAG)/") $"venv-project: ($WHEELS_URL) is another release's index"

    {
        project: {
            name: vllm-venv, version: "0", requires-python: $"==($PYTHON_VERSION).*"
            dependencies: ($pins | append ($rocm | where $it != vllm))
        }
        # the rocm index has no upload times, so --exclude-newer is pinned off for it alone
        tool: {uv: {
            sources: ($rocm | each {|p| {$p: {index: vllm-rocm}} } | into record)
            index: [{name: vllm-rocm, url: $WHEELS_URL, explicit: true, exclude-newer: false}]
        }}
    } | to toml
}

# Runs one build command as BUILD_USER, writing only STAGE, which it sees as PREFIX.
def build-run [input: path, command: list<string>]: nothing -> nothing {
    assert ($command | is-not-empty) "build-run: no command"
    assert ($input | str starts-with "/run/") $"build-run: the build's private /tmp hides ($input)"
    assert ($STAGE != $PREFIX) $"build-run: ($BUILD_USER) would write the installed ($PREFIX)"
    (^systemd-run --wait --pipe --collect --quiet --unit vllm-venv-build
        -p $"User=($BUILD_USER)" -p $"Group=($BUILD_USER)" -p ProtectSystem=strict -p ProtectHome=yes -p PrivateTmp=yes
        -p NoNewPrivileges=yes -p RemoveIPC=yes -p $"BindPaths=($STAGE):($PREFIX)"
        -p $"WorkingDirectory=($input)" -p $"Environment=HOME=($PREFIX)"
        -p $"Environment=UV_CACHE_DIR=($PREFIX | path join uv-cache)"
        -p $"Environment=UV_PYTHON_INSTALL_DIR=($PREFIX | path join python)" ...$command)
}

# Builds the venv as BUILD_USER into STAGE, moves it into PREFIX and restarts a running server; root runs no build code.
export def venv []: nothing -> nothing {
    assert ($BUILD_SYSUSERS_LINE | str starts-with $"u ($BUILD_USER) ") $"venv: sysusers would make another user than ($BUILD_USER)"
    assert ($STAGE =~ '^/var/lib/[^/]+$') $"venv: ($STAGE) is removed whole"
    let venv = $PREFIX | path join venv
    let platlib = $venv | path join lib $"python($PYTHON_VERSION)" site-packages
    # the step runs before the module's then-hooks, so it makes its user itself
    $BUILD_SYSUSERS_LINE | ^systemd-sysusers $"--replace=($BUILD_SYSUSERS)" -
    mkdir $STAGE
    ^chown $"($BUILD_USER):($BUILD_USER)" $STAGE
    ^chmod 700 $STAGE

    # under /run: the build's private /tmp hides the host's, and root's mktemp dir there is 0700
    tmp-dir-run --parent /run {|input|
        venv-project | save ($input | path join pyproject.toml)
        cp $UV_EXCLUDES ($input | path join uv-excludes.txt)
        cp $STUB_SOURCE ($input | path join mpi-cxx-stub.c)
        ^chmod -R a+rX $input

        build-run $input [uv venv --allow-existing --python $PYTHON_VERSION $venv]
        # --excludes: mooncake's bundled glog clashes with the system's and aborts the import
        build-run $input [
            uv pip install --only-binary ":all:" ...($SDIST_ONLY | each {|p| [--no-binary $p] } | flatten) --python $venv
            --exclude-newer $EXCLUDE_NEWER --excludes uv-excludes.txt -r pyproject.toml
        ]
        build-run $input [uv pip uninstall --python $venv -r uv-excludes.txt]
        # torch's RUNPATH is $ORIGIN, so the libmpi_cxx stub goes beside it
        build-run $input [
            cc -shared -fPIC -O2 -Wall -Werror "-Wl,-soname,libmpi_cxx.so.40"
            -o ($platlib | path join torch lib libmpi_cxx.so.40) mpi-cxx-stub.c
        ]
    }

    assert ([venv python] | all {|dir| $STAGE | path join $dir | path exists }) $"venv: ($STAGE) lacks a dir, the running one stays"
    # a failed build keeps STAGE, its download cache included, for the retry
    for dir in [venv python] {
        rm --recursive --force ($PREFIX | path join $dir)
        ^mv ($STAGE | path join $dir) $PREFIX
    }

    rm --recursive --force $STAGE
    prefix-own
    # a running server still maps the replaced tree
    ^systemctl try-restart vllm.service
}
