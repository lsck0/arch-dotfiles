use module.nu *

export const meta = {packages: {native: [v4l-utils]}, native_only: [system]}

export def system [cfg: record] {
    # a PATH wrapper (qvidcap.sh says why), not desktop-override: qvidcap is run from the CLI too
    if not ("/usr/bin/qvidcap" | path exists) { return [] }
    file-copy scripts/qvidcap.sh /usr/local/bin/qvidcap --mode 755
}
