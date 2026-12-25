use std/assert
use module.nu *
use ../boot/scripts/boot.nu [cmdline-set hooks-read hooks-write hooks-insert]

const HOOK_INSTALL = "/usr/lib/initcpio/install/sd-bootvine"
const UNITS = [bootvine.service bootvine-shutdown.service]
const VT_COLOURS = 16
# Shared by bootvine, its popup and ly; the console maps 24-bit colour to the nearest slot, so ly's hex comes from here
export const CONSOLE_PALETTE = [
    "0b0e14" f07178 aad94c e6b450 "39bae6" d2a6ff "1c6e8c" bfbdb6
    "565b66" f07178 aad94c e6b450 "39bae6" d2a6ff "39bae6" bfbdb6
]

# bootvine answers ask-password (LUKS, TPM2 pin) on tty12 from the initrd on; systemd's console agent stays on tty1
export const meta = {packages: {native: [bootvine]}, inputs: [$HOOK_INSTALL], native_only: [system]}

export def system [cfg: record] {
    assert ($HOOK_INSTALL in $meta.inputs) "bootvine: the hook's install script would appear without a rerun"
    assert ("bootvine" in $meta.packages.native) "bootvine: nothing installs its units"
    assert ($UNITS | all { $in =~ '^bootvine[\w-]*\.service$' }) $"bootvine: a unit of another package: ($UNITS | str join ' ')"
    [(step hooks) (if ($HOOK_INSTALL | path exists) { $UNITS | each { unit-enable $in } })]
}

# Puts sd-bootvine right after systemd once installed; a busybox initrd has no systemd, so bootvine starts in stage 2.
export def hooks-placed [hooks: list<string>, installed: bool]: nothing -> list<string> {
    if not $installed or "sd-bootvine" in $hooks or "systemd" not-in $hooks { return $hooks }
    hooks-insert $hooks sd-bootvine systemd --after
}

# The red, green and blue lines: each comma-joined channel of every palette slot, in slot order.
export def palette-channels [palette: list<string>]: nothing -> list<string> {
    let odd = $palette | where $it !~ '^[0-9a-fA-F]{6}$'
    assert ($odd | is-empty) $"palette-channels: not six hex digits: ($odd | to nuon)"
    let channels = [0 2 4] | each {|at| $palette | each { $"0x($in | str substring $at..($at + 1))" | into int } | str join "," }
    # a shorter list leaves the last slots at the kernel's own colours
    assert ($channels | all { ($in | split row "," | length) == ($palette | length) }) $"palette-channels: a slot is missing: ($channels | to nuon)"
    $channels
}

# vt.default_red, _grn and _blu: the palette as the kernel's default, so a VT reset keeps it too.
export def palette-cmdline [palette: list<string>]: nothing -> list<string> {
    assert ($palette | is-not-empty) "palette-cmdline: no colour, the kernel would get three empty lists"
    let words = [red grn blu] | zip (palette-channels $palette) | each { $"vt.default_($in.0)=($in.1)" }
    assert equal ($words | length) 3 $"palette-cmdline: a channel is missing: ($words | str join ' ')"
    $words
}

export def hooks []: nothing -> nothing {
    assert equal ($CONSOLE_PALETTE | length) $VT_COLOURS "bootvine: the kernel's palette has 16 slots"
    # the slots the console writes with, background and text
    assert ($CONSOLE_PALETTE.0 != $CONSOLE_PALETTE.7) "bootvine: text in the background's colour, an unlock prompt nobody can read"
    assert equal ($HOOK_INSTALL | path basename) sd-bootvine "bootvine: the hook placed is not the one installed"
    let hooks = hooks-read
    if "systemd" not-in $hooks {
        print "note: bootvine: HOOKS has no systemd hook, so bootvine starts after the initrd"
    }

    hooks-write (hooks-placed $hooks ($HOOK_INSTALL | path exists))

    # console=tty1 keeps /dev/console off bootvine's VT, so the console agent and an emergency shell open on tty1
    cmdline-set quiet loglevel=3 rd.udev.log_level=3 systemd.show_status=auto console=tty1 ...(palette-cmdline $CONSOLE_PALETTE)
}
