use std/assert
use module.nu *
use ../scripts/boot.nu [cmdline-set cmdline-unset key-of]

export const meta = {native_only: [system]}

export const options = {
    allow_smt: {
        type: bool
        default: false
        doc: "Keep hyperthreading despite MDS/MMIO, accepting the cross-sibling leak for the threads"
        label: "Allow SMT"
        apply: reboot
    }
    relax_mitigations: {
        type: bool
        default: false
        doc: ("Trade kernel hardening for speed on an old Intel cpu: retbleed=stuff for IBRS, no page zeroing on "
            + "alloc and free, a lazy iommu; a Kaby Lake laptop paid 1.4 us per syscall and faulted fresh memory "
            + "at 1 GB/s")
        label: "Relax mitigations"
        apply: reboot
    }
}

# Swapped in by key; Arch builds init_on_alloc on, so off is spelled out; retbleed=stuff is skylake's cheap fix
const RELAXED = [init_on_alloc=0 init_on_free=0 iommu.strict=0 retbleed=stuff]

# not set: lockdown (unsigned it87-dkms, bpf), debugfs=off (bpftrace), module.sig_enforce (dkms), iommu=pt
# split_lock_detect=off: warn mode only logs, and spotify's misaligned atomics alone wrote 1391 journal lines a boot
const TOKENS = [
    slab_nomerge init_on_alloc=1 init_on_free=1 randomize_kstack_offset=on vsyscall=none page_alloc.shuffle=1
    intel_iommu=on iommu.strict=1 split_lock_detect=off
]
const VULNS = [/sys/devices/system/cpu/vulnerabilities/mds /sys/devices/system/cpu/vulnerabilities/mmio_stale_data]

# Whether the cpu leaks across smt siblings, by hardware, not the smt state that nosmt itself turns off.
def smt-leaks []: nothing -> bool {
    let control = file-trim /sys/devices/system/cpu/smt/control notsupported

    (
        $env.FORM_FACTOR? != "vm" and $control != "notsupported"
        and (open --raw /proc/cpuinfo | str contains GenuineIntel)
        and ($VULNS | any {|f| ($f | path exists) and not (open --raw $f | str contains "Not affected") })
    )
}

export def system [cfg: record] {
    let smt = if not $cfg.allow_smt and (smt-leaks) { [nosmt] } else { [] }
    let extra = $smt ++ (if $cfg.relax_mitigations { $RELAXED } else { [] })
    let kept = $RELAXED | where $it in $TOKENS
    assert ($kept | is-empty) $"hardening: relaxed to what the hardening sets anyway: ($kept | str join ' ')"
    assert ($TOKENS ++ $RELAXED | all { $in !~ '\s' }) "hardening: a token with a space is two words on the cmdline"

    step harden ...$extra
}

export def harden [...extra: string]: nothing -> nothing {
    let unknown = $extra | where $it not-in ($RELAXED ++ [nosmt])
    assert ($unknown | is-empty) $"harden: tokens the verb never declares: ($unknown | str join ' ')"
    let tokens = harden-tokens $extra
    let keys = $tokens | each { key-of $in }
    # the unsets below must not take back what the set just wrote
    assert ("nosmt" in $extra or "nosmt" not-in $keys) "harden: nosmt is set and unset in one run"
    assert ("retbleed=stuff" in $extra or "retbleed" not-in $keys) "harden: retbleed is set and unset in one run"

    cmdline-set ...$tokens

    if "nosmt" not-in $extra { cmdline-unset nosmt }
    if "retbleed=stuff" not-in $extra { cmdline-unset retbleed }
}

# The tokens harden sets, one per key: default plus extra would reorder the cmdline, and rebuild boot, every run.
export def harden-tokens [extra: list<string>]: nothing -> list<string> {
    let keys = $extra | each { key-of $in }

    assert equal ($keys | uniq) $keys $"harden-tokens: a key twice in ($extra | to nuon)"

    let tokens = ($TOKENS | where {|t| (key-of $t) not-in $keys }) ++ $extra
    let set = $tokens | each { key-of $in }
    let lost = $TOKENS | each { key-of $in } | where $it not-in $set
    assert ($lost | is-empty) $"harden-tokens: hardening keys left to the kernel's default: ($lost | str join ' ')"
    assert equal ($set | uniq) $set $"harden-tokens: a key twice in ($tokens | to nuon)"
    $tokens
}
