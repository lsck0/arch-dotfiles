#!/usr/bin/nu --no-config-file
const KNOB = "/proc/sys/kernel/split_lock_mitigate"
const CPUINFO = "/proc/cpuinfo"
# an amd cpu has only bus_lock_detect: the kernel still offers the knob, which then changes nothing
const FLAG = "split_lock_detect"

# Whether /proc/cpuinfo's text names a cpu that traps split locks.
export def cpuinfo-split-lock-detect [cpuinfo: string]: nothing -> bool {
    $cpuinfo | lines | where ($it | str starts-with "flags") | get --optional 0 | default "" | split row ":"
    | get --optional 1 | default "" | split row --regex '\s+' | any { $in == $FLAG }
}

export def split-lock-detect []: nothing -> bool {
    cpuinfo-split-lock-detect (try { open --raw $CPUINFO } catch { "" })
}

def knob-set [value: string]: nothing -> nothing {
    if not (split-lock-detect) {
        print --stderr $"split-lock-mitigate: the cpu has no ($FLAG), nothing to set"
        return
    }

    if not ($KNOB | path exists) {
        print --stderr $"split-lock-mitigate: ($KNOB) missing, the kernel has no split lock mitigation to set"
        return
    }

    $value | save --force $KNOB
}

def main []: nothing -> nothing {
    print --stderr "usage: split-lock-mitigate on|off"
    exit 2
}

def "main on" []: nothing -> nothing { knob-set "1" }

def "main off" []: nothing -> nothing { knob-set "0" }
