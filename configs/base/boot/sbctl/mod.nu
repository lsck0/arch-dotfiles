use std/assert
use module.nu *
use ../scripts/boot.nu [EFI_SYSFS ESP SDBOOT_ESP_FILES UKI_DIR sbctl-ready sbctl-sign sbctl-unsigned]

export const meta = {packages: {native: [sbctl]}, volatile: true}

# the first byte of every DER certificate
const DER_SEQUENCE = "30"
const EFIVARS = $"($EFI_SYSFS)/efivars"
const PK_VAR = $"($EFIVARS)/PK-8be4df61-93ca-11d2-aa0d-00e098032b8c"
const PK_CERT = "/var/lib/sbctl/keys/PK/PK.pem"
const STATUS_FIELDS = ["Secure Boot" "Setup Mode"]
const KEY_CHOICES = [own microsoft]
const EVENT_LOG = "/sys/kernel/security/tpm0/binary_bios_measurements"

export def system [cfg: record] {
    if not ($EFI_SYSFS | path exists) { return [] }
    assert ($EFIVARS | str starts-with $EFI_SYSFS) $"sbctl: ($EFIVARS) is outside what the guard above looked at"
    step secure-boot (if (platform-has secure_boot_own_keys) { "own" } else { "microsoft" })
}

def enabled [field: string]: nothing -> bool {
    assert ($field in $STATUS_FIELDS) $"enabled: sbctl status has no ($field)"
    let status = ^sbctl status | lines
    # a renamed field would read as disabled
    if not ($status | any { str starts-with $"($field):" }) {
        error make {msg: $"sbctl: status prints no '($field)' line:\n($status | str join "\n")"}
    }
    $status | any { $in =~ ($field + ':\s+(\S+\s+)?Enabled') }
}

def sign-unsigned []: nothing -> nothing {
    let listed = sbctl-unsigned

    let extra = $SDBOOT_ESP_FILES | append (glob $"($UKI_DIR)/*.efi") | where {|f|
        ($f | path exists) and $f not-in $listed and not (^sbctl verify $f | str contains "is signed")
    }

    let files = $listed ++ $extra
    assert equal ($files | uniq) $files $"sbctl: a file signed twice: ($files | str join ' ')"
    assert ($SDBOOT_ESP_FILES | all { str starts-with $"($ESP)/" }) $"sbctl: a boot loader outside ($ESP)"
    sbctl-sign ...$files --announce
}

# Whether our PK is enrolled: some firmware (ami) clears SetupMode only at the next reset, the PK variable is proof.
def pk-enrolled []: nothing -> bool {
    if not ($PK_VAR | path exists) { return false }
    let cert = ^openssl x509 -in $PK_CERT -outform DER | into binary | encode hex
    assert ($cert == "" or ($cert | str starts-with $DER_SEQUENCE)) "sbctl: the PK certificate did not come out as DER"
    $cert != "" and (open --raw $PK_VAR | into binary | encode hex | str contains $cert)
}

def enroll [keys: string]: nothing -> nothing {
    # own keys enrolled over an active secure boot would lock out what the old ones signed
    assert (not (enabled "Secure Boot")) "enroll: secure boot is already on"
    assert (enabled "Setup Mode") "enroll: the firmware is not in setup mode"
    if not ($PK_CERT | path exists) { error make {msg: $"sbctl: no ($PK_CERT), nothing enrolled"} }

    if $keys == "own" and ($EVENT_LOG | path exists) {
        print "sbctl: enrolling own keys plus the TPM event log's option rom hashes, no Microsoft keys"
        let out = ^sbctl enroll-keys -t | complete

        # a machine without option roms has no hashes and -t refuses; nothing then needs microsoft's ca
        if $out.exit_code != 0 {
            print $out.stdout $out.stderr
            if ($out.stdout + $out.stderr | str contains "could not find any OpROM entries") { ^sbctl enroll-keys }
        }
    } else {
        if $keys == "own" {
            print ("note: sbctl: own keys wanted but no TPM event log to read option rom hashes from, "
                + "Microsoft's CA stays in db")
        }

        ^sbctl enroll-keys -m
    }
}

export def secure-boot [keys: string]: nothing -> nothing {
    assert ($keys in $KEY_CHOICES) $"secure-boot: ($keys) is none of ($KEY_CHOICES | str join ' ')"
    if (enabled "Secure Boot") {
        sign-unsigned
        return
    }

    if not (enabled "Setup Mode") {
        print ("note: sbctl: firmware not in Setup Mode and Secure Boot not enabled; "
            + "enable Setup Mode, then rerun dot apply")
        return
    }

    if not (sbctl-ready) { ^sbctl create-keys }
    if not (sbctl-ready) { error make {msg: "sbctl: create-keys left no owner GUID, nothing can be signed"} }
    sign-unsigned

    # efivarfs marks them immutable and enroll-keys then never writes PK; the firmware still guards them
    for var in (glob $"($EFIVARS)/{PK,KEK,db,dbx}-*") { ^chattr -i $var }
    enroll $keys

    if not (pk-enrolled) {
        error make {
            msg: "sbctl: enroll-keys ran but our PK is not in the PK variable (enroll failed or efivars locked)"
        }
    }

    print ("note: sbctl: keys enrolled and boot files signed. Check 'sbctl verify', enable Secure Boot in firmware, "
        + "reboot, rerun dot apply")
}
