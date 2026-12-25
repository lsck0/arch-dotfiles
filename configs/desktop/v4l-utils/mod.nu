use module.nu *
use std/assert

export const meta = {packages: {native: [v4l-utils]}, native_only: [system]}

export def system [cfg: record] {
    # a PATH wrapper (qvidcap.sh says why), not desktop-override: qvidcap is run from the CLI too
    if not ("/usr/bin/qvidcap" | path exists) { return [] }
    let wrapper = open --raw scripts/qvidcap.sh
    # a bare name would find the wrapper itself, first in PATH
    assert ($wrapper | str contains "\nexec /usr/bin/qvidcap ") "v4l-utils: the wrapper calls itself"
    assert ($wrapper | str contains "\nexport QT_QPA_PLATFORM=xcb\n") "v4l-utils: the wrapper leaves qvidcap on wayland"
    file-copy scripts/qvidcap.sh /usr/local/bin/qvidcap --mode 755
}
