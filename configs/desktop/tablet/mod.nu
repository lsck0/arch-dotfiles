use module.nu *

export const meta = {
    doc: "Userspace driver for the SZ PENG YI T1161 graphics tablet"
    packages: {native: [python-evdev]}
    native_only: [system]
}

const VENDOR_ID = "08f2"
const PRODUCT_ID = "6811"

export def system [cfg: record] {
    if (which udevadm | is-empty) { return [] }

    let plugged = glob /sys/bus/usb/devices/*/idProduct | any {|product_file|
        let dir = $product_file | path dirname
        let vendor = file-trim ($dir | path join idVendor)
        (file-trim $product_file) == $PRODUCT_ID and $vendor == $VENDOR_ID
    }

    # a tablet already plugged in gets no add event
    let nudge = if $plugged { "systemctl restart tablet-driver.service" }
    let restart = udev-reload --subsystem-match=input --subsystem-match=hidraw --and $nudge

    [
        # ahead of what restarts it: the udev nudge starts the unit, which runs this driver
        (unit-file services/tablet-driver.service)
        (file-copy scripts/tablet-driver.py /usr/local/bin/tablet-driver --mode 755 --then $restart)
        # 71- puts the uaccess tag in place before 73-seat-late.rules runs the builtin
        (udev-rules config/71-graphics-tablet.rules --then $restart)
    ]
}
