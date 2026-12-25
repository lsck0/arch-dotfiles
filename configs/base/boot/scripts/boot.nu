# only archinstall's layout: uefi, the fat esp at /boot (fmask/dmask 0077, root reads it)

use std/assert
use ../../../../scripts/lib/preserve.nu [preserve-once]

export const ESP = "/boot"
export const EFI_SYSFS = "/sys/firmware/efi"
export const CMDLINE = "/etc/kernel/cmdline"
# keys the kernel takes more than once; the last console= is /dev/console, the others (a serial line) still get output
const CMDLINE_REPEATABLE = [console]
const CMDLINE_TOKEN = '^[^\s=]+(=\S+)?$'
export const MKINITCPIO = "/etc/mkinitcpio.conf"
export const PRESETS = "/etc/mkinitcpio.d"
# the headers of both kernels base/boot/systemd-boot installs: a module with a dkms package declares them beside it
export const KERNEL_HEADERS = [linux-headers linux-lts-headers]
export const UKI_DIR = $"($ESP)/EFI/Linux"
const HOOK_DIRS = [/etc/initcpio/install /usr/lib/initcpio/install]
const PLAIN_KERNEL = $"($ESP)/vmlinuz-"
const SDBOOT_EFI = "/usr/lib/systemd/boot/efi/systemd-bootx64.efi"
export const SDBOOT_ESP_FILES = [$"($ESP)/EFI/systemd/systemd-bootx64.efi" $"($ESP)/EFI/BOOT/BOOTX64.EFI"]
# The barrier's watch: mkinitcpio's inputs, initramfs inputs other modules write, sbctl's keys (signing starts then)
export const BOOT_WATCH = [
    $MKINITCPIO /etc/mkinitcpio.conf.d $PRESETS $CMDLINE /etc/crypttab.initramfs
    /etc/modprobe.d /etc/vconsole.conf /etc/hostname
    /etc/bootvine.toml /etc/mkinitcpio-systemd-tool /etc/tinyssh
    /etc/systemd/system/initrd-tinysshd.service.d /etc/systemd/system/initrd-network.service.d
    /etc/systemd/system/systemd-networkd.service.d
    /etc/systemd/system/initrd-wifi@.service
    /var/lib/sbctl
]

export def esp-supported []: nothing -> bool {
    ($EFI_SYSFS | path exists) and (^stat -f -c %T $ESP | str trim) == "msdos"
}

export def cmdline-words []: nothing -> list<string> {
    if not ($CMDLINE | path exists) {
        mkdir ($CMDLINE | path dirname)
        open --raw /proc/cmdline | str trim | split row " " | where {|w| not ($w =~ '^(BOOT_IMAGE|initrd)=') }
        | str join " " | $"($in)\n" | save $CMDLINE
        assert ((open --raw $CMDLINE | str trim) != "") $"cmdline-words: /proc/cmdline gave ($CMDLINE) nothing to boot with"
    }

    preserve-once $CMDLINE
    open --raw $CMDLINE | str trim | split row " " | where $it != ""
}

def cmdline-save [words: list<string>]: nothing -> nothing {
    let text = $words | str join " "
    assert ("" not-in $words) $"cmdline-save: an empty word in ($text | to nuon)"
    if $text == (open --raw $CMDLINE | str trim) { return }
    # every uki takes its cmdline from here: an empty one boots no root
    assert ($text != "") $"cmdline-save: ($CMDLINE) would be emptied"
    $"($text)\n" | save --force $CMDLINE
    assert equal (open --raw $CMDLINE) $"($text)\n" $"cmdline-save: ($CMDLINE) does not hold what was written"
}

export def key-of [token: string]: nothing -> string {
    $token | split row "=" | first
}

# Each token replaces its key's other values; a repeatable key (console=) keeps them and puts the token last.
export def cmdline-set [...tokens: string]: nothing -> nothing {
    assert ($tokens | is-not-empty) "cmdline-set: no token"
    let odd = $tokens | where { $in !~ $CMDLINE_TOKEN }
    assert ($odd | is-empty) $"cmdline-set: not one key or key=value word: ($odd | to nuon)"
    let twice = $tokens | each { key-of $in } | uniq --repeated | where $it not-in $CMDLINE_REPEATABLE
    assert ($twice | is-empty) $"cmdline-set: a later value replaces an earlier one of ($twice | str join ' ')"
    if not (esp-supported) { return }
    cmdline-save (cmdline-words | cmdline-merge $tokens)
}

export def cmdline-merge [tokens: list<string>]: list<string> -> list<string> {
    let current = $in

    let merged = $tokens | reduce --fold $current {|token, words|
        if (key-of $token) in $CMDLINE_REPEATABLE {
            $words | where $it != $token | append $token
        } else {
            $words | where {|w| (key-of $w) != (key-of $token) or $w == $token } | if $token in $in { $in } else { $in | append $token }
        }
    }

    let keys = $tokens | each { key-of $in }
    let others = {|words: list<string>| $words | where { (key-of $in) not-in $keys } }
    assert equal (do $others $merged) (do $others $current) "cmdline-merge: a word of another key changed"
    assert ($tokens | all { $in in $merged }) $"cmdline-merge: a token is missing from ($merged | str join ' ')"
    $merged
}

export def cmdline-unset [...keys: string]: nothing -> nothing {
    assert ($keys | is-not-empty) "cmdline-unset: no key"
    assert ($keys | all { $in =~ '^[^\s=]+$' }) $"cmdline-unset: a token is no key, nothing would go: ($keys | to nuon)"
    if not ($CMDLINE | path exists) { return }
    cmdline-save (cmdline-words | where {|w| (key-of $w) not-in $keys })
}

export def hooks-read []: nothing -> list<string> {
    let line = open --raw $MKINITCPIO | lines | where ($it =~ '^HOOKS=\(') | get --optional 0
    if $line == null { error make {msg: $"no HOOKS=\( line in ($MKINITCPIO)"} }
    if $line !~ '\)' { error make {msg: $"HOOKS spans several lines in ($MKINITCPIO), write it on one"} }
    let hooks = $line | parse --regex '^HOOKS=\((?<h>.*)\)' | get 0.h | split row " " | where $it != ""
    if ($hooks | any { $in =~ '[#()"'']' }) { error make {msg: $"HOOKS in ($MKINITCPIO) is quoted or commented, write bare names: ($line)"} }
    $hooks
}

# Rewrites only the live HOOKS= line; the stock file's commented examples stay.
export def hooks-write [hooks: list<string>]: nothing -> nothing {
    if $hooks == (hooks-read) { return }
    assert ($hooks | is-not-empty) $"hooks-write: ($MKINITCPIO) would get no hook, an image that mounts nothing"
    let odd = $hooks | where { $in !~ '^[\w.+-]+$' }
    assert ($odd | is-empty) $"hooks-write: not hook names: ($odd | to nuon)"
    preserve-once $MKINITCPIO

    open --raw $MKINITCPIO | lines
    | each {|l| if ($l =~ '^HOOKS=\(') { $"HOOKS=\(($hooks | str join ' ')\)" } else { $l } }
    | collect | to text | save --force $MKINITCPIO

    assert equal (hooks-read) $hooks $"hooks-write: ($MKINITCPIO) reads back other hooks"
}

# hook placed right before anchor, or right after it with --after.
export def hooks-insert [hooks: list<string>, hook: string, anchor: string, --after]: nothing -> list<string> {
    assert ($anchor in $hooks) $"hooks-insert: no ($anchor) to place ($hook) by in ($hooks | str join ' ')"
    assert ($hook not-in $hooks) $"hooks-insert: ($hook) is already in ($hooks | str join ' ')"
    let at = ($hooks | enumerate | where item == $anchor | get 0.index) + (if $after { 1 } else { 0 })
    let placed = ($hooks | first $at) ++ [$hook] ++ ($hooks | skip $at)
    assert equal ($placed | where $it != $hook) $hooks "hooks-insert: another hook moved"
    let beside = $placed | where $it in [$hook $anchor]
    assert equal $beside (if $after { [$anchor $hook] } else { [$hook $anchor] }) $"hooks-insert: ($hook) on the wrong side of ($anchor)"
    $placed
}

export def sbctl-ready []: nothing -> bool {
    (which sbctl | is-not-empty) and (^sbctl status | str contains "Owner GUID")
}

export def uki-path [pkgbase: string]: nothing -> path {
    assert ($pkgbase != "") "uki-path: a preset without a name"
    assert ($pkgbase !~ '/') $"uki-path: ($pkgbase) leaves ($UKI_DIR)"
    $"($UKI_DIR)/arch-($pkgbase).efi"
}

# Runs sbctl and shows its output only on failure, so already signed files print nothing on every run.
export def --wrapped sbctl-quiet [...args: string]: nothing -> nothing {
    assert ($args.0? in [sign sign-all]) $"sbctl-quiet: ($args | str join ' ') has output worth reading"
    let out = ^sbctl ...$args | complete
    if $out.exit_code != 0 { error make {msg: $"sbctl ($args | str join ' '): ($out.stdout)($out.stderr)"} }
}

# Signs each file that exists and lists it in sbctl's database; --announce prints each one first.
export def sbctl-sign [...files: path, --announce]: nothing -> nothing {
    assert ($files | all { str starts-with "/" }) $"sbctl-sign: sbctl's database would keep a relative path: ($files | str join ' ')"
    let plain = $files | where { str starts-with $PLAIN_KERNEL }
    assert ($plain | is-empty) $"sbctl-sign: a signed plain kernel boots with any cmdline: ($plain | str join ' ')"
    for f in ($files | where ($it | path type) == file) {
        if $announce { print $"sbctl: signing ($f)" }
        sbctl-quiet sign -s $f
    }
}

# What sbctl verify reports unsigned, but plain kernels: signed, a type #1 esp entry could boot one with any cmdline.
export def sbctl-unsigned []: nothing -> list<path> {
    ^sbctl verify | lines | parse --regex '^[^/]*(?<path>/.*) is not signed$' | get path
    | where {|p| not ($p | str starts-with $PLAIN_KERNEL) }
}

# A hook whose package left (sd-bootvine once base/bootvine is off) fails every mkinitcpio, a kernel upgrade's too.
export def hooks-sweep []: nothing -> nothing {
    # without the package's own dir every hook would look gone
    if not ($HOOK_DIRS | any { path exists }) { error make {msg: "boot: no mkinitcpio install dir, HOOKS left as they are"} }
    let hooks = hooks-read
    let kept = $hooks | where {|h| $HOOK_DIRS | any {|d| $d | path join $h | path exists } }
    let dropped = $hooks | where $it not-in $kept

    if ($dropped | is-not-empty) { print $"boot: HOOKS dropped ($dropped | str join ' '), no install script left" }

    hooks-write $kept
}

# The boot barrier: one uki rebuild, then every boot file signed.
export def boot-commit []: nothing -> nothing {
    if (which mkinitcpio | is-empty) { return }
    # a missing one lets its change wait for the next kernel upgrade
    assert ([$MKINITCPIO $CMDLINE $PRESETS] | all { $in in $BOOT_WATCH }) "boot-commit: the barrier does not watch its own inputs"
    assert equal ($BOOT_WATCH | uniq) $BOOT_WATCH "boot-commit: a path watched twice"
    assert ($BOOT_WATCH | all { str starts-with "/" }) "boot-commit: a watched path is relative"
    assert ($SDBOOT_ESP_FILES | all { str starts-with $"($ESP)/" }) "boot-commit: a boot loader outside the ESP"
    # bootctl installs <name>.efi.signed over <name>.efi, under no other name
    assert ($SDBOOT_EFI | str ends-with ".efi") $"boot-commit: ($SDBOOT_EFI).signed is nothing bootctl looks for"

    hooks-sweep
    ^mkinitcpio -P

    if not (sbctl-ready) { return }

    # -s lists each uki in sbctl's database, so its pacman hook re-signs it after every kernel upgrade
    sbctl-sign ...(glob $"($PRESETS)/*.preset" | each { uki-path ($in | path parse | get stem) })
    sbctl-quiet sign -s -o $"($SDBOOT_EFI).signed" $SDBOOT_EFI
    sbctl-sign ...$SDBOOT_ESP_FILES
    sbctl-quiet sign-all

    let unsigned = sbctl-unsigned | str join " "
    if $unsigned != "" {
        error make {msg: $"boot: unsigned with secure boot keys enrolled, the next boot may fail: ($unsigned)"}
    }
}
