use module.nu *

export const meta = {
    reads: [desktop/hyprland]
    # raddbg writes its user file on its first start: the module evaluates again then to set the font
    inputs: [~/.config/raddbg/default.raddbg_user]
    packages: {
        pacman: [
            bloaty bpftrace codelldb-bin delve drgn flamegraph flamelens heaptrack hotspot kcachegrind lcov lldb ltrace
            py-spy raddebugger reptyr rr samply speedscope strace strace-tui tracy valgrind
        ]
    }
}

# raddbg is an X11 app that knows no display scale: its windows get the font size times the X11 scale (21 at 2)
export const options = {
    raddbg_font_px: {
        type: float
        default: 10.5
        doc: "raddbg's font size before the X11 scale; set once per value, a size picked in the app stays"
        label: "raddbg font size"
        min: 6
        max: 32
        step: 0.5
    }
}

export def link [cfg: record] {
    let user = xdg config raddbg default.raddbg_user
    let font = $cfg.raddbg_font_px * (xwayland-scale-for $cfg) | math round | into string
    [
        # once per scale, so a size picked in the app afterwards stays; only once raddbg wrote the file, so a machine
        # where it never ran has nothing pending
        (if (which raddbg | is-not-empty) and ($user | path exists) { step raddbg-font $font --creates $user --key $font })
        (if (which tracy-profiler | is-not-empty) {
            ini-merge (xdg config tracy tracy.ini) {achievements: {enabled: 0, asked: 1}} --missing-only
        })
    ] | compact
}

# Sets every window's font size in the user file raddbg keeps.
export def raddbg-font [size: string]: nothing -> nothing {
    let user = xdg config raddbg default.raddbg_user
    open --raw $user | str replace --all --regex '(?m)^(\s*font_size:)\s*\d+' $"${1} ($size)" | save --force $user
}
