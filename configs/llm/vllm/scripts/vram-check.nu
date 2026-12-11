#!/usr/bin/nu --no-config-file
# vllm.service ExecCondition: exit 0 when the card has share of its vram free, 1 to skip the start, 255 to fail it.
const EXIT_SKIP = 1
const EXIT_FAIL = 255

def main [device: path, share: float]: nothing -> nothing {
    let vram = try {
        {used: (open --raw ($device | path join mem_info_vram_used) | into int)
            total: (open --raw ($device | path join mem_info_vram_total) | into int)}
    } catch {|e|
        print --stderr $"vram-check: cannot read ($device)'s vram: ($e.msg)"
        exit $EXIT_FAIL
    }

    let free = ($vram.total - $vram.used) | into filesize
    let need = ($vram.total * $share) | math floor | into filesize

    if $free < $need {
        print --stderr $"vram-check: ($free) vram free, vllm needs ($need); not starting now"
        exit $EXIT_SKIP
    }
}
