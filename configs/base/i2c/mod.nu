# ddc monitor control: identical monitors without an edid serial confuse powerdevil, so ddc goes over i2c-dev

use std/assert
use module.nu *

export const meta = {native_only: [system]}

const MODULE = "i2c-dev"
const CONF = "/etc/modules-load.d/i2c-dev.conf"

export def system [cfg: record] {
    let load = $"modprobe ($MODULE) && udevadm trigger --subsystem-match=($MODULE)"
    assert ($MODULE =~ '^[\w-]+$') $"i2c: ($MODULE) is not one module name, in a root shell"
    assert ($CONF | str ends-with ".conf") $"i2c: systemd-modules-load skips ($CONF)"
    file-text $CONF $"($MODULE)\n" --then [sh -c $load]
}
