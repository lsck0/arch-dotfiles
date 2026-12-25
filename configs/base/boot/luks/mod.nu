use std/assert
use module.nu *
use ../scripts/boot.nu [cmdline-set hooks-read hooks-write hooks-insert MKINITCPIO]
use scripts/luks-root.nu [luks-root-partition]

export const meta = {packages: {native: [cryptsetup]}, volatile: true, writes: [/etc/crypttab]}

const MARKER = "# MARKER:arch-dotfiles/boot/luks"
const CRYPTTAB = "/etc/crypttab"
const ENTRY_OPTIONS = "luks,nofail,discard,perf-no-read-workqueue,perf-no-write-workqueue"
# PCR 15 before any volume key is measured into it
const PCR15_INITIAL = "0000000000000000000000000000000000000000000000000000000000000000"
const HEADER_STAMP = "luks-header"
const CRYPTO_CONF = "/etc/mkinitcpio.conf.d/luks-crypto-modules.conf"

def luks-parts []: nothing -> table {
    ^lsblk -J -l -o NAME,UUID,FSTYPE,TYPE | from json | get blockdevices | where fstype == crypto_LUKS and type == part
}

export def system [cfg: record] {
    if (luks-parts | is-empty) { return [] }
    # one of these volumes missing must not hold the boot
    assert ("nofail" in ($ENTRY_OPTIONS | split row ",")) $"luks: ($ENTRY_OPTIONS) makes a data volume a boot dependency"
    assert ($CRYPTTAB in $meta.writes) $"luks: ($CRYPTTAB) is written but not declared in writes"
    [(file-copy config/crypto-modules.conf $CRYPTO_CONF) (step configure)]
}

# Partitions no kept crypttab line opens, by luks-<uuid> name or device: archinstall's entry must not get a second unit.
export def luks-unlisted [kept: list<string>, parts: table]: nothing -> table {
    assert ($MARKER not-in $kept) "luks-unlisted: our own entries passed as kept ones, their volumes would lose them"
    let fields = $kept | str trim | where { $in != "" and not ($in | str starts-with "#") }
        | each { split row --regex '\s+' }
    assert ($fields | all { is-not-empty }) "luks-unlisted: a crypttab line without a name"
    let named = $fields | each { first }
    let devices = $fields | each { get --optional 1 | default "" }

    $parts | where {|p|
        let refs = [$"UUID=($p.uuid)" $"/dev/disk/by-uuid/($p.uuid)" $"/dev/($p.name)"]
        $"luks-($p.uuid)" not-in $named and ($refs | all { $in not-in $devices })
    }
}

def crypttab-write [root: any]: nothing -> nothing {
    let current = try { open --raw $CRYPTTAB } catch { $MARKER }
    let kept = $current | lines | take until {|l| $l == $MARKER }

    let parts = luks-parts
    let entries = luks-unlisted $kept ($parts | where name != $root) | where {|p|
        let disk = ^lsblk -dno PKNAME $"/dev/($p.name)" | str trim
        (^lsblk -dno RM,HOTPLUG $"/dev/($disk)" | str replace --all " " "" | str trim) == "00"
    } | each {|p| $"luks-($p.uuid)\tUUID=($p.uuid)\tnone\t($ENTRY_OPTIONS)" }

    let text = $kept | append $MARKER | append $entries | to text

    # the initramfs opens the root: an entry here would ask for it a second time
    let root_uuid = $parts | where name == $root | get --optional 0.uuid
    assert ($root_uuid == null or not ($entries | any { str contains $root_uuid })) $"luks: a crypttab entry for the root ($root)"
    assert ($entries | all { ($in | split row "\t" | length) == 4 }) $"luks: a crypttab entry without its four fields: ($entries | to nuon)"
    # the next run keeps what stands before the first marker
    assert equal ($text | lines | where $it == $MARKER | length) 1 "luks: crypttab would hold the marker more than once"

    if not ($current | str contains $MARKER) { preserve-once $CRYPTTAB }
    if $text == $current { return }
    $text | save --force $CRYPTTAB
    print $"luks: crypttab configured, ($entries | length) non-root LUKS volume\(s\)"
}

# Places sd-encrypt (encrypt without systemd); only systemd-cryptsetup reads rd.luks.options=fido2-device=auto.
def hook-place []: nothing -> nothing {
    let hooks = hooks-read
    let hook = if "systemd" in $hooks { "sd-encrypt" } else { "encrypt" }
    let present = $hooks | where $it in [sd-encrypt encrypt]

    if "sd-encrypt" not-in $present and (($present | is-not-empty) or $hook == "encrypt") {
        print ("note: luks: busybox encrypt ignores rd.luks.options, the yubikey unlock needs the systemd and "
            + "sd-encrypt hooks")
    }

    if ($present | is-not-empty) { return }

    for need in [filesystems block keyboard] {
        if $need not-in $hooks { error make {msg: $"luks: HOOKS has no `($need)` hook, refusing to place `($hook)`"} }
    }

    let placed = hooks-insert $hooks $hook filesystems
    let order = $placed | where $it in [$hook filesystems]
    assert equal $order [$hook filesystems] $"luks: the root would be mounted before it is opened: ($placed | str join ' ')"
    hooks-write $placed
}

# Sets the root's unlock options on the cmdline; the TPM2 enrol note and header reminder print once per keyslot change.
def root-unlock [part: string]: nothing -> nothing {
    assert ($part !~ '/') $"root-unlock: ($part) is a path, not the partition's name"
    # the json metadata: with systemd's token plugin the text dump prints every token after the first on stderr
    let header = ^cryptsetup luksDump --dump-json-metadata $"/dev/($part)"
    let stamp = $SYSTEM_STATE | path join $HEADER_STAMP
    let header_hash = $header | hash sha256
    assert ($header_hash =~ '^[0-9a-f]{64}$') $"root-unlock: ($header_hash) is no sha256"
    let header_changed = $header_hash != (file-trim $stamp)
    let unlock = unlock-plan ($header | from json | get tokens | values) $part $header_changed

    cmdline-set $unlock.cmdline
    for note in $unlock.notes { print $note }

    if $header_changed {
        mkdir $SYSTEM_STATE
        $"($header_hash)\n" | save --force $stamp
    }
}

# The root's rd.luks.options from its LUKS2 tokens, and the notes an apply prints for it, in order.
export def unlock-plan [tokens: list<record>, part: string, header_changed: bool]: nothing -> record<cmdline: string, notes: list<string>> {
    let types = $tokens | get --optional type | default []

    # with tpm2-measure-pcr, fido2-device=auto and no enrolled token fail the unlock without asking the passphrase
    let fido = "systemd-fido2" in $types

    # tpm2-device=auto without a tpm2 token logs "No valid TPM2 token data found" on every boot
    let tpm2 = "systemd-tpm2" in $types

    assert ($PCR15_INITIAL =~ '^0{64}$') "unlock-plan: the PCR 15 value is not a sha256 bank's reset state"

    let devices = [(if $tpm2 { 'tpm2-device=auto' }) (if $fido { 'fido2-device=auto' })] | compact

    # never TPM-only: any signed uki would unseal it unattended
    let enroll = $"systemd-cryptenroll --tpm2-device=auto --tpm2-with-pin=yes --tpm2-pcrs=7+15:sha256=($PCR15_INITIAL)"

    let notes = [
        (if not $fido {
            ("note: luks: no yubikey enrolled, once the stage chain is done: "
                + $"sudo systemd-cryptenroll --fido2-device=auto /dev/($part), then rerun dot apply")
        })
        (if not $tpm2 and $header_changed {
            $"note: luks: no TPM2 seal enrolled, for a measured-boot pin unlock: sudo ($enroll) /dev/($part), then rerun dot apply"
        })
        (if ($tokens | any {|t| $t.type? == "systemd-tpm2" and ($t | get --optional "tpm2-pin") == false }) {
            ("note: luks: a TPM2 seal without a pin unlocks any boot, replace it: "
                + $"sudo ($enroll) --wipe-slot=tpm2 /dev/($part)")
        })
        (if $header_changed { "luks: keyslots changed, back up the header: configs/base/boot/luks/scripts/header-backup.nu (as the admin)" })
    ] | compact

    assert (($devices | length) <= ($types | uniq | length)) $"unlock-plan: ($devices | str join ' ') without a token of its own"
    assert ($notes | all { $in =~ '^(note: )?luks: ' }) "unlock-plan: a note that does not name its module"

    # tries=0: the default 3, one spent on the token, drops a typo into an emergency shell whose root is locked
    let options = $devices | append [tpm2-measure-pcr=yes tries=0] | str join ","
    assert ($options !~ '\s') $"unlock-plan: ($options) does not stay one cmdline word"
    {cmdline: $"rd.luks.options=($options)", notes: $notes}
}

export def configure []: nothing -> nothing {
    let root = luks-root-partition
    assert ($root != "") "luks: the root partition has no name, it would get a crypttab entry of its own"
    crypttab-write $root

    if ($MKINITCPIO | path exists) { hook-place }
    if $root != null { root-unlock $root }
}
