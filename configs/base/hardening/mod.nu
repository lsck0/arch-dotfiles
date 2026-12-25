use std/assert
use module.nu *

export const meta = {native_only: [system]}

const SYSCTL = "/etc/sysctl.d/99-hardening.conf"

export def system [cfg: record] {
    let blocked = file-lines config/modprobe-hardening.conf | where { not ($in | str starts-with "#") }
    # blacklist alone still loads a module by name or as a dependency
    assert ($blocked | all { $in =~ '^install \S+ /bin/(false|true)$' }) $"hardening: a modprobe line that does not block: ($blocked | to nuon)"
    let settings = file-lines config/sysctl-hardening.conf | where { $in !~ '^[#;]' }
    assert ($settings | all { $in =~ '^-?[\w.*/-]+ *= *\S' }) $"hardening: a sysctl line without a value: ($settings | to nuon)"

    [
        # systemd-sysctl, not sysctl -p: only it expands the conf.* globs
        (file-copy config/sysctl-hardening.conf $SYSCTL --then [/usr/lib/systemd/systemd-sysctl $SYSCTL])
        (file-copy config/modprobe-hardening.conf /etc/modprobe.d/hardening.conf)
    ]
}
