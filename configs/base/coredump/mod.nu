use std/assert
use module.nu *
export use ../boot/scripts/boot.nu [cmdline-set]

export const options = {
    max_use: {
        type: string
        default: "256M"
        doc: "Total disk space systemd-coredump may keep across every stored core, systemd.coredump(5) size syntax"
        label: "Max total coredump storage"
    }
    process_size_max: {
        type: string
        default: "1G"
        doc: "Largest process core systemd-coredump will process at all, above it the core is skipped entirely"
        label: "Max process size to dump"
    }
    external_size_max: {
        type: string
        default: "1G"
        doc: "Largest core systemd-coredump will write to storage, independent of the process size limit"
        label: "Max stored core size"
    }
    retention: {
        type: string
        default: "7d"
        doc: "Age past which stored cores are deleted, tmpfiles.d(5) age syntax"
        label: "Coredump retention"
    }
}

export def system [cfg: record] {
    let storage = {MAX_USE: $cfg.max_use, PROCESS_SIZE_MAX: $cfg.process_size_max, EXTERNAL_SIZE_MAX: $cfg.external_size_max}
    let conf = open --raw config/10-storage.conf
    assert ($storage | columns | all {|key| $conf | str contains $"@($key)@" }) "coredump: 10-storage.conf leaves a size option out"
    assert (open --raw config/coredump-tmpfiles.conf | str contains "@RETENTION@") "coredump: the tmpfiles rule ignores the retention"

    [
        (file-render config/10-storage.conf /etc/systemd/coredump.conf.d/10-storage.conf $storage)
        # sorts before systemd.conf, so its age wins
        (file-render config/coredump-tmpfiles.conf /etc/tmpfiles.d/coredump.conf {RETENTION: $cfg.retention})
        (if $env.FORM_FACTOR? != "wsl" {
            [(step cmdline-set efi_pstore.pstore_disable=0) (unit-enable systemd-pstore.service)]
        })
    ]
}
