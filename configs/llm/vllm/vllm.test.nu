#!/usr/bin/env -S nu --no-config-file
# prefix-root-owned on missing, own and root-owned dirs; served off when disabled or shareless; vram-check's skip,
# pass and fail exits against a fake card; on a ROCm machine, system's prefix-own and keyed venv steps and the ExecCondition naming the card.

use std/assert
use mod.nu [prefix-root-owned served system venv-project]

const HERE = path self .
const ROOT_OWNED = "/usr/share/licenses"
const VRAM_CHECK = "scripts/vram-check.nu"
const VRAM_TOTAL = 16000000000
const EXIT_SKIP = 1
const EXIT_FAIL = 255
const CFG = {
    model: m, model_revision: r, tool_call_parser: hermes, reasoning_parser: qwen3, gpu_memory_utilization: 0.5
    kv_cache_dtype: fp8
    context: 65536
    idle_min: 5
}

def main [] {
    let dir = mktemp --directory --tmpdir dot-vllm-test-XXXXXX
    let cases = [[name dir want]; ["missing dir" ($dir | path join missing) false] ["user-owned dir" $dir false]
        ["root-owned tree" $ROOT_OWNED true]]
    let failed = $cases | where {|c| (prefix-root-owned $c.dir) != $c.want }

    rm --recursive $dir
    for c in $failed { print --stderr $"vllm.test: ($c.name): got (not $c.want)" }
    assert ($failed | is-empty) $"($failed | length) of ($cases | length) prefix-root-owned cases failed"

    # the socket's presence varies by machine; disabled or shareless never serves
    assert not (served ($CFG | insert enable false)) "served while disabled"
    assert not (served ($CFG | insert enable true | update gpu_memory_utilization null)) "served without a share"
    assert not (served null) "served without llm/vllm"

    cd $HERE
    vram-check-exits
    rocm-index-explicit

    # system reads the venv's sources relative to the module dir, as converge runs it
    let steps = system $CFG | where kind == step

    if ($steps | is-empty) {
        print --stderr "vllm.test: system skipped: no ROCm GPU"
        return
    }

    assert equal ($steps.target | take 2) [prefix-own venv] "first steps"
    let venv = $steps | where target == venv | first
    assert equal $venv.creates "/opt/vllm/venv/bin/python" "venv creates"
    assert equal ($venv.key | str length) 64 $"venv key ($venv.key) is not a sha256"
    # unit-file declares a one-row table, not a record
    let unit = system $CFG | where ($it | describe) =~ '^table' | each { first } | where target ends-with /vllm.service | first
    let condition = $unit.content | lines | where $it starts-with ExecCondition= | first

    assert ($condition =~ '^ExecCondition=/usr/local/bin/vllm-vram-check /sys/bus/pci/devices/[^ ]+ 0\.50$') $condition
}

# The rocm index serves only the names mapped to it, each a direct dependency, as uv applies no source to a transitive one.
def rocm-index-explicit [] {
    let project = venv-project | from toml
    let index = $project.tool.uv.index | where name == vllm-rocm | first
    let sourced = $project.tool.uv.sources | transpose name source
    let names = $project.project.dependencies | each { split row --regex '[=<>~!\[ ]' | first }
    let stray = $sourced | where {|s| $s.source != {index: vllm-rocm} or $s.name not-in $names }

    assert $index.explicit "rocm index not explicit"
    assert ($stray | is-empty) $"sources not a direct rocm-index dependency: ($stray.name | str join ' ')"
    assert ([vllm torch rocm rocm-sdk-device-gfx1100] | all { $in in $sourced.name }) "rocm wheels not mapped to the index"
}

# 0 with the share free, EXIT_SKIP short of it (vllm.service inactive, not failed), EXIT_FAIL on an unreadable card.
def vram-check-exits [] {
    let card = mktemp --directory --tmpdir dot-vllm-card-XXXXXX
    $VRAM_TOTAL | save ($card | path join mem_info_vram_total)
    let cases = [[name used share want]; ["share free" 4000000000 0.7 0] ["game holds vram" 9000000000 0.7 $EXIT_SKIP]
        ["unreadable card" null 0.7 $EXIT_FAIL]]

    let failed = $cases | where {|c|
        if $c.used == null { rm --force ($card | path join mem_info_vram_used) } else {
            $c.used | save --force ($card | path join mem_info_vram_used)
        }
        (^nu --no-config-file $VRAM_CHECK $card $c.share | complete | get exit_code) != $c.want
    }
    rm --recursive $card

    for c in $failed { print --stderr $"vllm.test: vram-check ($c.name): want exit ($c.want)" }
    assert ($failed | is-empty) $"($failed | length) of ($cases | length) vram-check cases failed"
}
