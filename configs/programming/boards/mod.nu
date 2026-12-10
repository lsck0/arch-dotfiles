use module.nu *

export const meta = {packages: {pacman: [avrdude]}}

# Seat access to Arduboy FX and Espressif boards over their USB serial or JTAG unit, without the uucp group and its
# re-login. A board already plugged in gets no add event; the tty has the vendor only as usb_id's property, not an
# attribute.
export def system [cfg: record] {
    [
        (udev-rules config/71-arduboy.rules --then (udev-reload --action=change --property-match=ID_VENDOR_ID=2341
            --and "udevadm trigger --action=change --property-match=ID_VENDOR_ID=1b4f"))
        (udev-rules config/71-espressif.rules --action=change --property-match=ID_VENDOR_ID=303a --property-match=ID_MODEL_ID=1001)
    ]
}
