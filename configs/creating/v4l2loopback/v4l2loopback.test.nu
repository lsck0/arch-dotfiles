#!/usr/bin/env -S nu --no-config-file
# The virtual camera's number and label agree wherever they are written: the kernel module, pipewire, wireplumber.

use std/assert
use checks.nu [check checks-exit]
use mod.nu [LABEL detect options system]

const HERE = path self .
const NUMBER = 42

def main []: nothing -> nothing {
    cd $HERE
    let found = detect {video_nr: null} | get video_nr
    let named = $"/sys/class/video4linux/video($found)/name"
    let owner = if ($named | path exists) { open --raw $named | str trim } else { $LABEL }
    let modprobe = system {video_nr: $NUMBER} | where target == /etc/modprobe.d/v4l2loopback.conf | first | get content
    let wanted = $"options v4l2loopback devices=1 video_nr=($NUMBER) card_label=\"($LABEL)\" exclusive_caps=1"
    assert not ($modprobe | str contains "@") $"a placeholder is left in ($modprobe)"
    let node = open --raw config/virtcam-pipewire.conf
    assert ($node | str contains "path = /dev/video@VIDEO_NR@") "pipewire opens another device than the module makes"

    checks-exit v4l2loopback.test [
        (check "a number the option takes" true ($found in $options.video_nr.min..$options.video_nr.max))
        (check "free, or the virtual camera itself" $LABEL $owner)
        (check "the kernel module's options" $wanted ($modprobe | str trim))
        (check "wireplumber hides the raw device by its label" 1 (
            open --raw config/virtcam-wireplumber.conf | lines | where $it =~ 'api\.v4l2\.cap\.card = "@LABEL@"' | length
        ))
    ]
}
