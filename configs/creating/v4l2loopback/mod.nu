use module.nu *
use ../../base/boot/scripts/boot.nu [KERNEL_HEADERS]

# out of tree and unsigned: loading it taints the kernel, so only machines with OBS's virtual camera carry it
export const meta = {
    packages: {native: ([v4l2loopback-dkms v4l2loopback-utils] ++ $KERNEL_HEADERS)}
    native_only: [system]
}

export const options = {
    video_nr: {
        type: int?
        default: null
        doc: "/dev/video<n> of the OBS virtual camera; null: a loaded one's, else the first free from 10, past webcams"
        label: "Virtual camera device"
        min: 0
        max: 255
        apply: reboot
    }
}

const LABEL = "OBS Virtual Camera"
const FIRST_FREE = 10

export def detect [cfg: record]: nothing -> record {
    let devices = glob /sys/class/video4linux/video* | each {|d|
        let name = file-trim ($d | path join name)
        {nr: ($d | path basename | str replace video "" | into int), name: $name}
    }
    let loaded = $devices | where name == $LABEL | get --optional 0.nr
    {video_nr: ($loaded | default ($FIRST_FREE.. | where $it not-in $devices.nr | first))}
}

export def system [cfg: record] {
    [
        (file-copy config/v4l2loopback.conf /etc/modules-load.d/v4l2loopback.conf)
        (file-render config/v4l2loopback-options.conf /etc/modprobe.d/v4l2loopback.conf
            {VIDEO_NR: $cfg.video_nr, LABEL: $LABEL})
    ]
}

export def link [cfg: record] {
    if (which pipewire | is-empty) or $env.FORM_FACTOR? == "wsl" { return [] }
    let config = xdg config

    [
        # read at pipewire and wireplumber start only; restarting either would drop live audio and video
        (file-render config/virtcam-pipewire.conf ($config | path join pipewire pipewire.conf.d virtcam.conf)
            {VIDEO_NR: $cfg.video_nr, LABEL: $LABEL})
        (file-render config/virtcam-wireplumber.conf ($config | path join wireplumber wireplumber.conf.d virtcam.conf)
            {LABEL: $LABEL})
    ]
}
