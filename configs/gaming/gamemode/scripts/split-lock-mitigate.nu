#!/usr/bin/nu --no-config-file
use std/assert

const KNOB = "/proc/sys/kernel/split_lock_mitigate"
const CPUINFO = "/proc/cpuinfo"
# an amd cpu has only bus_lock_detect: the kernel still offers the knob, which then changes nothing
const FLAG = "split_lock_detect"

# Whether /proc/cpuinfo's text names a cpu that traps split locks.
export def cpuinfo-split-lock-detect [cpuinfo: string]: nothing -> bool {
    assert ($FLAG !~ '\s') $"cpuinfo-split-lock-detect: ($FLAG) is no single word, it would match nothing"
    let found = $cpuinfo | lines | where ($it | str starts-with "flags") | get --optional 0 | default "" | split row ":"
        | get --optional 1 | default "" | split row --regex '\s+' | any { $in == $FLAG }

    assert (not $found or ($cpuinfo | str contains $FLAG)) $"cpuinfo-split-lock-detect: found a ($FLAG) that is not there"
    let first = $cpuinfo | lines | where ($it | str starts-with "flags") | get --optional 0 | default ""
    let shape = '^flags\s*:(.*\s)?' + $FLAG + '(\s|$)'
    assert equal $found ($first =~ $shape) "cpuinfo-split-lock-detect: two readings of the flags differ"
    $found
}

export def split-lock-detect []: nothing -> bool {
    assert ($CPUINFO | str starts-with "/proc/") $"split-lock-detect: ($CPUINFO) is not the kernel's"
    let text = try { open --raw $CPUINFO } catch { "" }
    assert ($text == "" or $text =~ '(?m)^processor\s*:') $"split-lock-detect: ($CPUINFO) names no processor"
    cpuinfo-split-lock-detect $text
}

def knob-set [value: string]: nothing -> nothing {
    assert ($value in ["0" "1"]) $"knob-set: the kernel takes 0 or 1, not ($value)"
    assert ($KNOB | str starts-with "/proc/sys/") $"knob-set: ($KNOB) is no sysctl"
    # with another knob of the kernel's 1 may mean the opposite
    assert equal ($KNOB | path basename) split_lock_mitigate "knob-set: 1 has to mean mitigated"
    if not (split-lock-detect) {
        print --stderr $"split-lock-mitigate: the cpu has no ($FLAG), nothing to set"
        return
    }

    if not ($KNOB | path exists) {
        print --stderr $"split-lock-mitigate: ($KNOB) missing, the kernel has no split lock mitigation to set"
        return
    }

    if not (is-admin) { error make {msg: $"split-lock-mitigate: only root sets ($KNOB), run it through pkexec"} }
    assert equal ($KNOB | path type) file $"knob-set: ($KNOB) is no file"
    let before = open --raw $KNOB | str trim
    assert ($before in ["0" "1"]) $"knob-set: ($KNOB) held ($before)"
    $value | save --force $KNOB
    assert equal (open --raw $KNOB | str trim) $value $"knob-set: ($KNOB) does not read back"
}

def main []: nothing -> nothing {
    print --stderr "usage: split-lock-mitigate on|off"
    exit 2
}

def "main on" []: nothing -> nothing { knob-set "1" }

def "main off" []: nothing -> nothing { knob-set "0" }
