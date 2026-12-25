use module.nu *
use std/assert

export const meta = {
    doc: "Userspace driver for the SZ PENG YI T1161 graphics tablet"
    packages: {native: [python-evdev]}
    native_only: [system]
}

const VENDOR_ID = "08f2"
const PRODUCT_ID = "6811"

export def system [cfg: record] {
    if (which udevadm | is-empty) { return [] }
    # the rules start the unit on a plug, the driver opens the hidraw node of the same ids
    let rules = open --raw config/71-graphics-tablet.rules
    assert ($rules | str contains $'ATTRS{idVendor}=="($VENDOR_ID)"') $"tablet: the rules wait for another vendor than ($VENDOR_ID)"
    let driver = open --raw scripts/tablet-driver.py | str lowercase
    assert ($driver | str contains $"product = 0x($PRODUCT_ID)") $"tablet: the driver opens another tablet than ($PRODUCT_ID)"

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
