#!/usr/bin/env -S nu --no-config-file
use std/assert

# GiB, the base the bar's system panel uses under the same G suffix
const KIB_PER_GIB = 1048576

def main [] {
    assert equal $KIB_PER_GIB (1024 * 1024) "lockscreen-stats: another base than the bar's"
    let load = open /proc/loadavg | split row " " | first | into float
    let load_pct = $load * 100 / (sys cpu | length) | math round
    let meminfo = open --raw /proc/meminfo | parse --regex '(?m)^(?<key>MemTotal|MemAvailable):\s+(?<kib>\d+) kB' | transpose -r -d
    let total_gib = ($meminfo.MemTotal | into int) / $KIB_PER_GIB
    let used_gib = (($meminfo.MemTotal | into int) - ($meminfo.MemAvailable | into int)) / $KIB_PER_GIB
    let mem = $"($used_gib | into string -d 1)/($total_gib | into string -d 1)G"

    # compact durations, the shell's form: 2w 3d 8h 17m
    let up = ^uptime -p | str replace --regex '^up ' "" | str replace --all "," ""
        | str replace --regex ' weeks?' "w" | str replace --regex ' days?' "d"
        | str replace --regex ' hours?' "h" | str replace --regex ' minutes?' "m"

    # ` / ` parts separate readings, as the shell's UI language has it
    let label = $"(^uname -r | str trim) / load ($load_pct)% / mem ($mem) / up ($up | str trim)"
    assert equal ($label | lines | length) 1 "lockscreen-stats: hyprlock's label is one line"
    print $label
}
