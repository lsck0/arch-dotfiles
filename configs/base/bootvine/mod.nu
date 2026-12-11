use module.nu *
use ../boot/scripts/boot.nu [cmdline-set hooks-read hooks-write hooks-insert]

const HOOK_INSTALL = "/usr/lib/initcpio/install/sd-bootvine"
const UNITS = [bootvine.service bootvine-shutdown.service]
# Shared by bootvine, its popup and ly; the console maps 24-bit colour to the nearest slot, so ly's hex comes from here
export const CONSOLE_PALETTE = [
    "0b0e14" f07178 aad94c e6b450 "39bae6" d2a6ff "1c6e8c" bfbdb6
    "565b66" f07178 aad94c e6b450 "39bae6" d2a6ff "39bae6" bfbdb6
]

# bootvine answers ask-password (LUKS, TPM2 pin) on tty12 from the initrd on; systemd's console agent stays on tty1
export const meta = {packages: {native: [bootvine]}, inputs: [$HOOK_INSTALL], native_only: [system]}

export def system [cfg: record] {
    [(step hooks) (if ($HOOK_INSTALL | path exists) { $UNITS | each { unit-enable $in } })]
}

# Puts sd-bootvine right after systemd once installed; a busybox initrd has no systemd, so bootvine starts in stage 2.
export def hooks-placed [hooks: list<string>, installed: bool]: nothing -> list<string> {
    if not $installed or "sd-bootvine" in $hooks or "systemd" not-in $hooks { return $hooks }
    hooks-insert $hooks sd-bootvine systemd --after
}

# The red, green and blue lines: each comma-joined channel of every palette slot, in slot order.
export def palette-channels [palette: list<string>]: nothing -> list<string> {
    [0 2 4] | each {|at| $palette | each { $"0x($in | str substring $at..($at + 1))" | into int } | str join "," }
}

# vt.default_red, _grn and _blu: the palette as the kernel's default, so a VT reset keeps it too.
export def palette-cmdline [palette: list<string>]: nothing -> list<string> {
    [red grn blu] | zip (palette-channels $palette) | each { $"vt.default_($in.0)=($in.1)" }
}

export def hooks []: nothing -> nothing {
    let hooks = hooks-read
    if "systemd" not-in $hooks {
        print "note: bootvine: HOOKS has no systemd hook, so bootvine starts after the initrd"
    }

    hooks-write (hooks-placed $hooks ($HOOK_INSTALL | path exists))

    # console=tty1 keeps /dev/console off bootvine's VT, so the console agent and an emergency shell open on tty1
    cmdline-set quiet loglevel=3 rd.udev.log_level=3 systemd.show_status=auto console=tty1 ...(palette-cmdline $CONSOLE_PALETTE)
}
