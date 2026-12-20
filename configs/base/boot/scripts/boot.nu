# only archinstall's layout: uefi, the fat esp at /boot (fmask/dmask 0077, root reads it)

export const ESP = "/boot"
export const EFI_SYSFS = "/sys/firmware/efi"
export const CMDLINE = "/etc/kernel/cmdline"
# keys the kernel takes more than once; the last console= is /dev/console, the others (a serial line) still get output
const CMDLINE_REPEATABLE = [console]
export const MKINITCPIO = "/etc/mkinitcpio.conf"
export const PRESETS = "/etc/mkinitcpio.d"
# the headers of both kernels base/boot/systemd-boot installs: a module with a dkms package declares them beside it
export const KERNEL_HEADERS = [linux-headers linux-lts-headers]
const BACKUP = ".arch-dotfiles-backup"
export const UKI_DIR = $"($ESP)/EFI/Linux"
const HOOK_DIRS = [/etc/initcpio/install /usr/lib/initcpio/install]
const SDBOOT_EFI = "/usr/lib/systemd/boot/efi/systemd-bootx64.efi"
export const SDBOOT_ESP_FILES = [$"($ESP)/EFI/systemd/systemd-bootx64.efi" $"($ESP)/EFI/BOOT/BOOTX64.EFI"]
# The barrier's watch: mkinitcpio's inputs, initramfs inputs other modules write, sbctl's keys (signing starts then)
export const BOOT_WATCH = [
    $MKINITCPIO /etc/mkinitcpio.conf.d $PRESETS $CMDLINE /etc/crypttab.initramfs
    /etc/modprobe.d /etc/vconsole.conf /etc/hostname
    /etc/bootvine.toml /etc/mkinitcpio-systemd-tool /etc/tinyssh
    /etc/systemd/system/initrd-tinysshd.service.d /etc/systemd/system/initrd-network.service.d
    /etc/systemd/system/initrd-wifi@.service
    /var/lib/sbctl
]

export def esp-supported []: nothing -> bool {
    ($EFI_SYSFS | path exists) and (^stat -f -c %T $ESP | str trim) == "msdos"
}

export def backup-once [file: path]: nothing -> nothing {
    if not ($"($file)($BACKUP)" | path exists) { ^install -m644 $file $"($file)($BACKUP)" }
}

export def cmdline-words []: nothing -> list<string> {
    if not ($CMDLINE | path exists) {
        mkdir ($CMDLINE | path dirname)
        open --raw /proc/cmdline | str trim | split row " " | where {|w| not ($w =~ '^(BOOT_IMAGE|initrd)=') }
        | str join " " | $"($in)\n" | save $CMDLINE
    }

    backup-once $CMDLINE
    open --raw $CMDLINE | str trim | split row " " | where $it != ""
}

def cmdline-save [words: list<string>]: nothing -> nothing {
    let text = $words | str join " "
    if $text != (open --raw $CMDLINE | str trim) { $"($text)\n" | save --force $CMDLINE }
}

export def key-of [token: string]: nothing -> string {
    $token | split row "=" | first
}

# Each token replaces its key's other values; a repeatable key (console=) keeps them and puts the token last.
export def cmdline-set [...tokens: string]: nothing -> nothing {
    if not (esp-supported) { return }
    cmdline-save (cmdline-words | cmdline-merge $tokens)
}

export def cmdline-merge [tokens: list<string>]: list<string> -> list<string> {
    let current = $in

    $tokens | reduce --fold $current {|token, words|
        if (key-of $token) in $CMDLINE_REPEATABLE {
            $words | where $it != $token | append $token
        } else {
            $words | where {|w| (key-of $w) != (key-of $token) or $w == $token } | if $token in $in { $in } else { $in | append $token }
        }
    }
}

export def cmdline-unset [...keys: string]: nothing -> nothing {
    if not ($CMDLINE | path exists) { return }
    cmdline-save (cmdline-words | where {|w| (key-of $w) not-in $keys })
}

export def hooks-read []: nothing -> list<string> {
    let line = open --raw $MKINITCPIO | lines | where ($it =~ '^HOOKS=\(') | get --optional 0
    if $line == null { error make {msg: $"no HOOKS=\( line in ($MKINITCPIO)"} }
    $line | parse --regex '^HOOKS=\((?<h>.*)\)' | get 0.h | split row " " | where $it != ""
}

# Rewrites only the live HOOKS= line; the stock file's commented examples stay.
export def hooks-write [hooks: list<string>]: nothing -> nothing {
    if $hooks == (hooks-read) { return }
    backup-once $MKINITCPIO

    open --raw $MKINITCPIO | lines
    | each {|l| if ($l =~ '^HOOKS=\(') { $"HOOKS=\(($hooks | str join ' ')\)" } else { $l } }
    | collect | to text | save --force $MKINITCPIO
}

# hook placed right before anchor, or right after it with --after.
export def hooks-insert [hooks: list<string>, hook: string, anchor: string, --after]: nothing -> list<string> {
    let at = ($hooks | enumerate | where item == $anchor | get 0.index) + (if $after { 1 } else { 0 })
    ($hooks | first $at) ++ [$hook] ++ ($hooks | skip $at)
}

export def sbctl-ready []: nothing -> bool {
    (which sbctl | is-not-empty) and (^sbctl status | str contains "Owner GUID")
}

export def uki-path [pkgbase: string]: nothing -> path {
    $"($UKI_DIR)/arch-($pkgbase).efi"
}

# Runs sbctl and shows its output only on failure, so already signed files print nothing on every run.
export def --wrapped sbctl-quiet [...args: string]: nothing -> nothing {
    let out = ^sbctl ...$args | complete
    if $out.exit_code != 0 { error make {msg: $"sbctl ($args | str join ' '): ($out.stdout)($out.stderr)"} }
}

# Signs each file that exists and lists it in sbctl's database; --announce prints each one first.
export def sbctl-sign [...files: path, --announce]: nothing -> nothing {
    for f in ($files | where ($it | path type) == file) {
        if $announce { print $"sbctl: signing ($f)" }
        sbctl-quiet sign -s $f
    }
}

# What sbctl verify reports unsigned, but plain kernels: signed, a type #1 esp entry could boot one with any cmdline.
export def sbctl-unsigned []: nothing -> list<path> {
    ^sbctl verify | lines | parse --regex '^[^/]*(?<path>/.*) is not signed$' | get path
    | where {|p| not ($p | str starts-with $"($ESP)/vmlinuz-") }
}

# A hook whose package left (sd-bootvine once base/bootvine is off) fails every mkinitcpio, a kernel upgrade's too.
export def hooks-sweep []: nothing -> nothing {
    let hooks = hooks-read
    let kept = $hooks | where {|h| $HOOK_DIRS | any {|d| $d | path join $h | path exists } }
    let dropped = $hooks | where $it not-in $kept

    if ($dropped | is-not-empty) { print $"boot: HOOKS dropped ($dropped | str join ' '), no install script left" }

    hooks-write $kept
}

# The boot barrier: one uki rebuild, then every boot file signed.
export def boot-commit []: nothing -> nothing {
    if (which mkinitcpio | is-empty) { return }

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
