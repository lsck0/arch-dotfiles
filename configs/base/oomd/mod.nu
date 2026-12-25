use std/assert
use module.nu *

export const meta = {inputs: [/usr/bin/notify-send]}

const OOMD = "/usr/lib/systemd/system/systemd-oomd.service"
const SESSION_LOW_MAX = 2GiB
const SESSION_LOW_PERCENT = 15

export const options = {
    session_memory_low: {
        type: filesize?
        default: null
        doc: "session.slice's MemoryLow, the desktop working set a build's reclaim keeps; null: 15% of RAM, 2 GiB max"
        label: "Desktop memory reserve"
    }
    pressure_limit_percent: {
        type: int
        default: 50
        doc: "Memory pressure past which systemd-oomd kills the worst app.slice cgroup, held for 20 s"
        label: "OOM pressure limit (%)"
        min: 10
        max: 99
    }
}

def systemd-size [value: any]: nothing -> string {
    let size = $value | into filesize
    assert ($size >= 1MiB) $"systemd-size: ($size) rounds down to nothing"
    let text = if ($size mod 1GiB) == 0B { $"($size // 1GiB)G" } else { $"($size // 1MiB)M" }
    assert ($text =~ '^[1-9]\d*[GM]$') $"systemd-size: systemd reads no size from ($text)"
    $text
}

export def detect [cfg: record]: nothing -> record {
    let low = [$SESSION_LOW_MAX ((sys mem).total * $SESSION_LOW_PERCENT / 100)] | math min
    assert ($low > 0B) "oomd: no memory total, the desktop would keep nothing"
    assert ($low <= $SESSION_LOW_MAX) $"oomd: the desktop would hold back ($low) from every build"
    {session_memory_low: $low}
}

export def system [cfg: record] {
    if not ($OOMD | path exists) { return [] }
    let limit = $cfg.pressure_limit_percent
    # 0 kills at the first stall, 100 never
    assert ($limit > 0) $"oomd: a pressure limit of ($limit)%"
    assert ($limit < 100) $"oomd: a pressure limit of ($limit)%"
    [
        (unit-enable systemd-oomd.service --now)
        (file-render config/oomd.conf /etc/systemd/oomd.conf.d/10-oomd.conf {LIMIT: $limit}
            --then (unit-restart systemd-oomd.service --if-running))
        # protection reaches session.slice only through every ancestor slice
        (dropin user.slice services/user-protect.slice.conf --name 10-protect.conf)
        (dropin user-.slice services/user-protect.slice.conf --name 10-protect.conf)
        (dropin user@.service services/user-protect.service.conf --name 10-protect.conf)
    ]
}

export def link [cfg: record] {
    if not ($OOMD | path exists) { return [] }
    assert ($cfg.session_memory_low != null) "oomd: detect gave no memory reserve"
    assert (open --raw services/session-protect.slice.conf | str contains "@MEMORY_LOW@") "oomd: the session slice ignores the reserve"
    [
        (dropin app.slice services/oomd-app.slice.conf --name 10-oomd.conf)
        (dropin session.slice services/session-protect.slice.conf --name 10-protect.conf
            --values {MEMORY_LOW: (systemd-size $cfg.session_memory_low)})
        # a server has no notification daemon to tell
        (if (command-exists notify-send) {
            unit-file services/oom-notify.service --values {DOTFILES: $env.DOTFILES} --enable --now
        })
    ]
}
