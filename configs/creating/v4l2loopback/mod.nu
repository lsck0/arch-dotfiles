use module.nu *
use ../../base/boot/scripts/boot.nu [KERNEL_HEADERS]
use std/assert

# out of tree and unsigned: loading it taints the kernel, so only machines with OBS's virtual camera carry it
export const meta = {
    packages: {native: ([v4l2loopback-dkms v4l2loopback-utils] ++ $KERNEL_HEADERS)}
    native_only: [system link]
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

export const LABEL = "OBS Virtual Camera"
const FIRST_FREE = 10

export def detect [cfg: record]: nothing -> record {
    let devices = glob /sys/class/video4linux/video* | each {|d|
        let name = file-trim ($d | path join name)
        {nr: ($d | path basename | str replace video "" | into int), name: $name}
    }
    let loaded = $devices | where name == $LABEL | get --optional 0.nr
    let free = $loaded | default ($FIRST_FREE.. | where $it not-in $devices.nr | first)
    assert ($free in $options.video_nr.min..$options.video_nr.max) $"v4l2loopback: detected ($free), outside the option's own range"
    assert ($loaded != null or $free not-in $devices.nr) $"v4l2loopback: /dev/video($free) is another device"
    {video_nr: $free}
}

export def system [cfg: record] {
    assert ($cfg.video_nr != null) "v4l2loopback: no device number, detect answers one"
    # modprobe.d ends the quoted label at a quote
    assert ("\"" not-in $LABEL) $"v4l2loopback: the label ($LABEL) cannot be quoted"
    [
        (file-copy config/v4l2loopback.conf /etc/modules-load.d/v4l2loopback.conf)
        (file-render config/v4l2loopback-options.conf /etc/modprobe.d/v4l2loopback.conf
            {VIDEO_NR: $cfg.video_nr, LABEL: $LABEL})
    ]
}

export def link [cfg: record] {
    if not (command-exists pipewire) { return [] }
    let config = xdg config
    assert ($cfg.video_nr != null) "v4l2loopback: no device number, detect answers one"
    assert (open --raw config/virtcam-wireplumber.conf | str contains "@LABEL@") "v4l2loopback: wireplumber would show the camera a second time"

    [
        # read at pipewire and wireplumber start only; restarting either would drop live audio and video
        (file-render config/virtcam-pipewire.conf ($config | path join pipewire pipewire.conf.d virtcam.conf)
            {VIDEO_NR: $cfg.video_nr, LABEL: $LABEL})
        (file-render config/virtcam-wireplumber.conf ($config | path join wireplumber wireplumber.conf.d virtcam.conf)
            {LABEL: $LABEL})
    ]
}
