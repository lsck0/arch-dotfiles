use module.nu *
use std/assert
use ../../base/nftables/mod.nu [devtools-guard]
use scripts/ollama-ensure-models.nu [SMALL LARGE EMBEDDING CODING LONG_CONTEXT LONG_CONTEXT_TOKENS OLLAMA_PORT]

# arch's ollama is the cpu build; each of these dirs is a gpu backend package's (rocm/compute adds ollama-rocm,
# ollama-cuda or ollama-vulkan come from the platform's extra_packages); vulkan serves every vendor
const VULKAN = "/usr/lib/ollama/vulkan*"
const BACKENDS = {amd: ["/usr/lib/ollama/rocm_*" $VULKAN], nvidia: ["/usr/lib/ollama/cuda_*" $VULKAN], intel: [$VULKAN]}
# a backend arriving changes models-pulled: this module and every one asking models-pulled (alpaca, hermes) re-plan
export const BACKEND_INPUTS = ["/usr/lib/ollama/rocm_*" "/usr/lib/ollama/cuda_*" $VULKAN]

# heretic-llm (abliteration) and llmfit (which models fit this machine) ride along with the local model runner;
# a backend arriving re-plans the pull
export const meta = {packages: {pacman: [heretic-llm llmfit ollama]}, inputs: $BACKEND_INPUTS}

# restarting ollama alone stops its bound proxy, which cancels ollama's start job; the socket restarts both
const RESTART = [systemctl stop ollama-proxy.service ollama.service]
# kept free when no gpu reports its vram
const GPU_OVERHEAD_FALLBACK = 512MiB
# the pinned set is pulled only beside a gpu this large: an apu's carveout reports a few hundred MB of vram
const VRAM_MIN = 8GiB
# the api has no auth and its write endpoints (create, copy, delete, pull) rebuild what hermes and dictation run:
# fw-devtools (base/nftables) keeps every uid but the desktop owners off the socket, and all but the proxy off ollama
const BACKEND_PORT = 11435
const BACKEND_USER = "ollama"
# the pinned models are tens of GB
const MODELS_TIMEOUT = 6hr

export const options = {
    vram_percent: {
        type: int
        default: 80
        doc: ("Share of the largest gpu's vram ollama may fill; the rest stays free for the desktop, and a model that "
            + "does not fit runs partly on the cpu")
        label: "VRAM share (%)"
        min: 0
        max: 100
    }
    parallel: {
        type: int
        default: 4
        doc: "Requests one loaded model answers at once; each slot holds its own context in vram"
        label: "Parallel requests"
        min: 1
    }
    keep_alive_min: {
        type: int
        default: 30
        doc: "Idle minutes before a loaded model is unloaded and ollama stops"
        label: "Keep alive (min)"
        min: 1
        max: 1440
    }
    pull_models: {
        type: bool
        default: true
        doc: "Pull the pinned models (tens of GB) where a gpu has the vram for them; off leaves the store to ollama pull"
        label: "Pull pinned models"
    }
    prune_unpinned: {
        type: bool
        default: true
        doc: "Remove every model the pins do not keep after a pull, those pulled by hand included"
        label: "Remove unpinned models"
    }
}

# Whether ollama has the gpu backend for this gpu installed.
def gpu-backed [gpu: record]: nothing -> bool {
    # a backend outside the inputs would arrive without a new plan
    assert ($BACKENDS | values | flatten | all { $in in $BACKEND_INPUTS }) "gpu-backed: a backend's dir is no input of this module"
    $BACKENDS | get --optional $gpu.vendor | default [] | any {|pattern| glob $pattern | is-not-empty }
}

# Whether link pulls and builds the pinned models, LONG_CONTEXT among them, which needs a gpu ollama can run them on;
# gpus: a gpu-list the caller already has.
export def models-pulled [cfg: record, gpus?: table]: nothing -> bool {
    assert ($VRAM_MIN > $GPU_OVERHEAD_FALLBACK) $"models-pulled: ($VRAM_MIN) leaves no room for a model"
    if not $cfg.pull_models { return false }
    let gpus = if $gpus == null { gpu-list } else { $gpus }
    $gpus | any {|gpu| $gpu.vram >= $VRAM_MIN and (gpu-backed $gpu) }
}

export def link [cfg: record] {
    # the script's own hash too: a changed prune or ensure rule reruns it without a pin bump
    let digests = [$SMALL.pin $LARGE.pin $EMBEDDING.pin $CODING.pin]
    assert ($digests | all { $in =~ '^[0-9a-f]{64}$' }) $"link: a pin of ($digests) is no sha256"
    let script = open --raw scripts/ollama-ensure-models.nu | hash sha256
    let keep = if $cfg.prune_unpinned { [] } else { [--keep-unpinned] }
    let pins = [...$digests $LONG_CONTEXT $LONG_CONTEXT_TOKENS $script ...$keep]
        | str join "\n" | hash sha256 | str substring 0..<12
    let gpus = gpu-list

    # a gpu big enough for the models but without a backend: say so, the pull would otherwise just not happen
    for gpu in ($gpus | where {|gpu| $gpu.vram >= $VRAM_MIN and not (gpu-backed $gpu) }) {
        let package = {amd: "ollama-rocm (rocm/compute's rocm option) or ollama-vulkan", nvidia: "ollama-cuda or ollama-vulkan"}
            | get --optional $gpu.vendor | default "ollama-vulkan"
        log-note ($"llm/ollama: no backend for the ($gpu.vendor) gpu, so it runs on the cpu and pulls no models;"
            + $" ($package) in the platform's extra_packages adds it")
    }

    [
        (link-commands scripts/ollama-ensure-models.nu)
        (if (models-pulled $cfg $gpus) {
            (exec ollama-models [nu --no-config-file ($env.PWD | path join scripts ollama-ensure-models.nu) ...$keep]
                --key $pins --network --timeout $MODELS_TIMEOUT)
        })
    ]
}

export def system [cfg: record] {
    assert ($OLLAMA_PORT != $BACKEND_PORT) $"system: the proxy would connect to itself on ($BACKEND_PORT)"
    assert ("restart" not-in $RESTART) "system: a restart of ollama alone cancels its own start"
    let decls = [
        (devtools-guard ollama $OLLAMA_PORT --backend $BACKEND_PORT --backend-user $BACKEND_USER)
        (unit-file services/ollama-proxy.service --values {KEEP_ALIVE_MIN: $cfg.keep_alive_min, BACKEND_PORT: $BACKEND_PORT})
        (unit-sandbox ollama-proxy.service)
        (unit-file services/ollama.socket --values {PORT: $OLLAMA_PORT} --enable --now)
        (dropin ollama.service services/listen.conf --values {BACKEND_PORT: $BACKEND_PORT} --then $RESTART)
        ([services/hardening.conf services/gpu.conf services/log-filter.conf]
            | each { dropin ollama.service $in --then $RESTART })
        (dropin ollama.service services/perf.conf --values {GPU_OVERHEAD: (gpu-overhead $cfg), PARALLEL: $cfg.parallel}
            --then $RESTART)
        (dropin ollama.service services/keep-alive.conf --values {KEEP_ALIVE_MIN: $cfg.keep_alive_min} --then $RESTART)
    ]

    let files = $decls | decls-flatten | where kind == file and content != null
    assert ($files | all { $in.content !~ '@[A-Z_]+@' }) "system: a unit keeps a placeholder"
    assert equal ($files.target | uniq) $files.target "system: two drop-ins share one file"
    $decls
}

# Bytes ollama leaves free: what vram_percent leaves of the largest gpu.
def gpu-overhead [cfg: record]: nothing -> int {
    assert ($cfg.vram_percent <= 100) $"gpu-overhead: ($cfg.vram_percent) percent of the vram"
    let vram = gpu-list | get vram | append 0b | math max
    let free = if $vram == 0b { $GPU_OVERHEAD_FALLBACK } else { $vram * (100 - $cfg.vram_percent) / 100 }
    assert ($free >= 0b) $"gpu-overhead: ($free) kept free"
    assert ($vram == 0b or $free <= $vram) $"gpu-overhead: ($free) kept free of ($vram)"
    $free | into int
}
