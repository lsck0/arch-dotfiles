use module.nu *

export const meta = {packages: {native: [usbutils]}, volatile: true}

const VALIDITY_UNITS = [python3-validity.service open-fprintd-resume.service open-fprintd-suspend.service]

# lsusb -d filters: the sensors python-validity supports; other Validity ids are libfprint's own.
const VALIDITY_USB_FILTERS = [138a:0090 138a:0097 138a:009d 06cb:009a]
const UDEV_RULES_DIR = "/etc/udev/rules.d"

# The python-validity sensor ids present; masking fprintd without one would leave a real sensor without a driver.
export def validity-sensor-ids []: nothing -> list<string> {
    if not (command-exists lsusb) { return [] }
    $VALIDITY_USB_FILTERS | each {|filter| ^lsusb -d $filter | complete | get stdout | lines }
    | flatten | parse --regex 'ID (?<id>[0-9a-f]{4}:[0-9a-f]{4})' | get id | uniq
}

def validity-udev-matches []: nothing -> string {
    $VALIDITY_USB_FILTERS | split column ":" vendor product
    | each { $'ATTRS{idVendor}=="($in.vendor)", ATTRS{idProduct}=="($in.product)", GOTO="python_validity_match"' }
    | str join "\n"
}

export def system [cfg: record] {
    if not (unit-installed python3-validity.service) { return [] }

    if (validity-sensor-ids | is-empty) {
        # only while masked: each unmask reloads systemd, which warns about the bus name open-fprintd shares with it
        let masked = (^systemctl is-enabled fprintd.service | complete | get stdout | str trim) == "masked"

        return [
            ($VALIDITY_UNITS | each { unit-disable $in --now })
            (if $masked { exec "unmask fprintd" [systemctl unmask fprintd.service] })
        ]
    }

    [
        (dropin python3-validity.service services/override.conf --then (unit-restart python3-validity.service --if-running))
        (dropin open-fprintd-resume.service services/open-fprintd-resume.conf)
        (dropin open-fprintd.service services/open-fprintd.conf --then (unit-restart open-fprintd.service --if-running))
        (file-render config/60-python-validity.rules $"($UDEV_RULES_DIR)/60-python-validity.rules"
            {MATCHES: (validity-udev-matches)} --then (udev-reload))
        ($VALIDITY_UNITS | each { unit-enable $in })
        (unit-mask fprintd.service --now)
    ]
}
