use std/assert
use module.nu *

# openocd, probe-rs and libsigrok bring the uaccess rules of the probes and logic analyzers they drive
export const meta = {
    packages: {
        pacman: [avrdude esptool openocd picocom platformio-core probe-rs pulseview sigrok-cli sigrok-firmware-fx2lafw]
    }
}

# Seat access to USB serial ports without the uucp group and its re-login, and without platformio-core-udev, whose rules
# open the boards to every local user. A board already plugged in gets no add event.
export def system [cfg: record] {
    let serial = open --raw config/71-usb-serial.rules
    assert ($serial | str contains 'SUBSYSTEM=="tty"') "boards: 71-usb-serial.rules lacks the subsystem it triggers"
    assert ($serial | str contains 'TAG+="uaccess"') "boards: 71-usb-serial.rules gives the seat nothing"
    udev-rules config/71-usb-serial.rules --action=change --subsystem-match=tty
}
