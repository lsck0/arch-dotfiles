use std/assert
use module.nu *

export const meta = {
    reads: [desktop/hyprland]
    # raddbg writes its user file on its first start: the module evaluates again then to set the font
    inputs: [~/.config/raddbg/default.raddbg_user]
    packages: {
        pacman: [
            bloaty bpftrace cgdb codelldb-bin delve drgn flamegraph flamelens gdb heaptrack hotspot kcachegrind lcov
            lldb ltrace nnd py-spy raddebugger renderdoc reptyr rr samply speedscope strace strace-tui tracy uv
            valgrind
        ]
    }
}

# raddbg is an X11 app that knows no display scale: its windows get the font size times the X11 scale (21 at 2)
export const options = {
    raddbg_font_px: {
        type: float
        default: 10.5
        doc: "raddbg's font size before the X11 scale; set once per value, a size picked in the app stays"
        label: "Raddbg font size"
        min: 6
        max: 32
        step: 0.5
    }
    user_profiling: {
        type: bool
        default: true
        doc: "kernel.perf_event_paranoid=1, so rr, perf, samply and hotspot record as the user; off keeps the kernel's 2"
        label: "Profiling as the user"
    }
}

const PERF_SYSCTL = "/etc/sysctl.d/60-debugging-perf.conf"
# AMD family 0x17 on is Zen, where rr records only once the packaged unit has cleared the SpecLockMap bit
const ZEN_FAMILY_MIN = 23
const RR_UNIT = "/usr/lib/systemd/system/zen_workaround.service"

# a renderdoc config without its magic key is rejected with an error dialog and replaced by the defaults
const RENDERDOC_MAGIC = "rdocConfigData"
const RENDERDOC_CONFIG_VERSION = 1
# nietzschian-debugger reads ANTHROPIC_API_KEY from the environment; this module only installs it. The commit pins
# the tool, --exclude-newer freezes its floating deps (anthropic, click, rich)
const NIETZSCHIAN_URL = "https://github.com/DilawarShafiq/nietzschian-debugger"
const NIETZSCHIAN_COMMIT = "b71b3c7f00652159d689fdcaa2ebc06bb6aeca55" # v0.5.2, 2026-10-28
const NIETZSCHIAN_FROZEN = "2026-10-28"

export def system [cfg: record] {
    let hook = open --raw config/rr-unit-mode.hook
    assert ($hook | str contains $"chmod 644 ($RR_UNIT)") $"debugging: the pacman hook fixes another unit than ($RR_UNIT)"
    assert equal ($RR_UNIT | path parse | get stem) zen_workaround "debugging: the unit made plain is not the one enabled"
    let cpu = open /proc/cpuinfo | lines | where $it =~ '^(vendor_id|cpu family)' | first 2 | parse "{key}\t: {value}"
        | transpose --header-row --as-record
    let zen = $cpu.vendor_id? == "AuthenticAMD" and ($cpu."cpu family"? | default "0" | into int) >= $ZEN_FAMILY_MIN

    [
        (file-text $PERF_SYSCTL $"kernel.perf_event_paranoid = (if $cfg.user_profiling { 1 } else { 2 })\n"
            --then [/usr/lib/systemd/systemd-sysctl $PERF_SYSCTL])
        # rr ships its unit executable; the hook fixes each upgrade, the step the copy installed now
        (file-copy config/rr-unit-mode.hook /etc/pacman.d/hooks/rr-unit-mode.hook --then [/usr/bin/chmod 644 $RR_UNIT])
        (if $zen { unit-enable zen_workaround.service --now })
    ]
}

export def link [cfg: record] {
    let user = xdg config raddbg default.raddbg_user
    let scale = xwayland-scale-for $cfg
    let font = $cfg.raddbg_font_px * $scale | math round | into string
    assert ($scale >= 1) $"debugging: an X11 scale of ($scale) shrinks raddbg and renderdoc"
    assert ($NIETZSCHIAN_COMMIT =~ '^[0-9a-f]{40}$') $"debugging: ($NIETZSCHIAN_COMMIT) pins no commit"

    [
        (file-copy config/gdbinit (xdg config gdb gdbinit))
        (files-into ($nu.home-dir | path join .cgdb) config/cgdbrc)
        (files-into ($nu.home-dir | path join .nnd) config/nnd/keys)
        # once per scale, so a size picked in the app stays; only after raddbg wrote its file, so nothing waits on it
        (if (command-exists raddbg) and ($user | path exists) { step raddbg-font $font --creates $user --key $font })
        (if (command-exists tracy-profiler) {
            ini-merge (xdg config tracy tracy.ini) {achievements: {enabled: 0, asked: 1}} --missing-only
        })
        (json-merge (xdg data qrenderdoc UI.config) [
            (json-set [$RENDERDOC_MAGIC] $RENDERDOC_CONFIG_VERSION)
            (json-set [Analytics_TotalOptOut] true)
        ])
        # qrenderdoc cannot capture wayland windows; qt on xcb ignores GDK_SCALE, so it takes xwayland's scale itself
        (desktop-exec renderdoc.desktop qrenderdoc --env-vars {QT_QPA_PLATFORM: xcb, QT_SCALE_FACTOR: $scale})
        (if (command-exists uv) {
            let source = $"nietzschian-debugger @ git+($NIETZSCHIAN_URL)@($NIETZSCHIAN_COMMIT)"
            (exec nietzschian-install [uv tool install -q --force --exclude-newer $NIETZSCHIAN_FROZEN $source]
                --key $"($NIETZSCHIAN_COMMIT) ($NIETZSCHIAN_FROZEN)" --undo [uv tool uninstall nietzschian-debugger] --network)
        })
    ]
}

# Sets every window's font size in the user file raddbg keeps.
export def raddbg-font [size: string]: nothing -> nothing {
    # raddbg drops a user file it cannot parse, with every setting in it
    assert ($size =~ '^\d+$') $"debugging: raddbg takes whole font sizes, not ($size)"
    let user = xdg config raddbg default.raddbg_user
    let before = open --raw $user
    let after = $before | str replace --all --regex '(?m)^(\s*font_size:)\s*\d+' $"${1} ($size)"
    assert equal ($after | lines | length) ($before | lines | length) "debugging: setting the font size changed raddbg's other lines"
    $after | save --force $user
}
