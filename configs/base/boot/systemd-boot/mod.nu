use std/assert
use module.nu *
use ../scripts/boot.nu [ESP CMDLINE BOOT_WATCH MKINITCPIO PRESETS cmdline-words esp-supported hooks-sweep uki-path]
export use ../scripts/boot.nu [boot-commit]

# its barrier rebuilds and signs the boot chain once after a system run that changed any of BOOT_WATCH
export const meta = {
    # linux-lts is the fallback kernel; the headers come with a dkms package (KERNEL_HEADERS)
    packages: {native: [amd-ucode intel-ucode kernel-modules-hook linux linux-lts mkinitcpio]}
    volatile: true
    barrier: {run: boot-commit, watch: $BOOT_WATCH}
    # edited in place, line by line, by every module that calls boot.nu's cmdline-set or hooks-write
    writes: [$CMDLINE $MKINITCPIO $PRESETS]
}

export const options = {
    menu_timeout_s: {
        type: int
        default: 0
        doc: "Seconds the boot menu waits before the default entry; 0 hides it, a held key still shows it"
        label: "Boot menu timeout (s)"
        min: 0
        max: 60
    }
}

export def system [cfg: record] {
    assert ([$CMDLINE $MKINITCPIO $PRESETS] | all { $in in $BOOT_WATCH }) "systemd-boot: a file it writes is not watched, no image would take it"
    if $env.FORM_FACTOR? == "wsl" or not (esp-supported) { return [] }

    [
        # mkinitcpio's systemd hook leaves /etc/hostname out: the initrd would run as the fallback hostname
        (file-copy config/hostname.conf /etc/mkinitcpio.conf.d/hostname.conf)
        (step install ($cfg.menu_timeout_s | into string))
        # not a pacman hook: bootctl update would race sbctl's re-sign hook for the last place in hook order
        (unit-enable systemd-boot-update.service)
        # kernel-modules-hook keeps the running kernel's modules through an upgrade; this drops them after the next boot
        (unit-enable linux-modules-cleanup.service)
    ]
}

export def install [menu_timeout_s: string]: nothing -> nothing {
    assert ($menu_timeout_s =~ '^\d+$') $"systemd-boot: a menu timeout of ($menu_timeout_s)"
    let loader = open --raw config/loader.conf | text-render {TIMEOUT: $menu_timeout_s}
    assert ($loader !~ '@[A-Z_]+@') "systemd-boot: loader.conf keeps a placeholder"

    # every run, not only the barrier's: a pacman kernel upgrade rebuilds with the HOOKS line as it stands
    hooks-sweep

    let words = cmdline-words
    let subvol = (^findmnt -no FSROOT / | str trim) == "/" or ($words | any { $in =~ 'subvol=' })

    if not ($words | any { $in =~ '^root=' }) or not $subvol {
        error make {msg: $"($CMDLINE) lacks root= or the root subvol, not switching to ukis"}
    }

    for preset in (glob $"($PRESETS)/*.preset") {
        let pkgbase = $preset | path parse | get stem

        let want = open --raw $preset | lines
            | where {|l| not ($l =~ '^#?default_(image|uki|cmdline)=') }
            | each {|l| if ($l =~ '^PRESETS=') { "PRESETS=('default')" } else { $l } }
            | append [$'default_uki="(uki-path $pkgbase)"' $'default_cmdline="($CMDLINE)"']
            | to text

        if $want == (open --raw $preset) { continue }
        preserve-once $preset
        $want | save --force $preset

        # a kernel installed during the stage chain built a plain image with the stage keyfile in it
        rm --force $"($ESP)/initramfs-($pkgbase).img" $"($ESP)/initramfs-($pkgbase)-fallback.img"
    }

    if (^bootctl $"--esp-path=($ESP)" is-installed | complete).exit_code != 0 { ^bootctl $"--esp-path=($ESP)" install }

    # save, not install -m: a chmod on the fmask=0077 fat esp fails
    mkdir $"($ESP)/loader"

    if $loader != (try { open --raw $"($ESP)/loader/loader.conf" } catch { "" }) {
        $loader | save --force $"($ESP)/loader/loader.conf"
    }
}
