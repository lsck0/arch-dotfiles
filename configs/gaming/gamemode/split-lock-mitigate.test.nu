#!/usr/bin/env -S nu --no-config-file
# split-lock-mitigate acts only on a cpu whose flags name split_lock_detect.

use std/assert
use scripts/split-lock-mitigate.nu [cpuinfo-split-lock-detect]

def main [] {
    let intel = "processor\t: 0\nflags\t\t: fpu vme split_lock_detect bus_lock_detect\nbugs\t\t: spectre_v1\n"
    let amd = "processor\t: 0\nflags\t\t: fpu vme bus_lock_detect\nbugs\t\t: split_lock_detect_lookalike\n"

    assert (cpuinfo-split-lock-detect $intel) "an intel flags line with split_lock_detect"
    assert not (cpuinfo-split-lock-detect $amd) "an amd cpu with only bus_lock_detect"
    assert not (cpuinfo-split-lock-detect "") "an unreadable cpuinfo"
    assert not (cpuinfo-split-lock-detect "flags\t\t: split_lock_detected\n") "a flag that only starts with it"
}
