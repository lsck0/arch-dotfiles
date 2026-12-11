#!/usr/bin/env -S nu --no-config-file
# CLASSES first match wins, so a narrower glob behind a wider one would leave its credential unaudited.
use scripts/audit.nu [CLASSES LAB_SOURCED secret-class declared-findings lab-sourced-findings]
use std/assert

def class-cases []: nothing -> nothing {
    let cases = [
        [path class];
        [initramfs-ssh/host/sshkeydir/.ed25519.sk ssh]
        [initramfs-ssh/host/sshkeydir/ed25519.pk "-"]
        [syncthing/host/key.pem identity]
        [syncthing/gui-password password]
        [syncthing/host/cert.pem "-"]
        [wireguard/pc.conf wireguard]
        [wireguard/phone.png "-"]
        [pgp/private.asc identity]
        [pgp/other-public.asc "-"]
        [alloy/host api]
        [unknown/file ""]
    ]

    for c in $cases { assert equal (secret-class $c.path) $c.class $c.path }

    # no glob stands behind one that swallows it: a path made from it gets its own class
    for row in $CLASSES {
        let path = $row.glob | str replace --all "*" "x"
        assert equal (secret-class $path) $row.class $"($row.glob) is shadowed by an earlier glob"
    }
}

def declared-cases []: nothing -> nothing {
    let hosts = [pc notebook]
    let held = [wifi alloy/pc alloy/notebook initramfs-ssh/pc/sshkeydir/.ed25519.sk]

    let cases = [
        [name declared fails notes];
        ["held" [{module: a, entry: wifi} {module: a, entry: "alloy/{host}"}] [] 0]
        ["renamed" [{module: a, entry: "alloy-{host}"}] [alloy-pc alloy-notebook] 0]
        ["missing for one host" [{module: a, entry: "syncthing/{host}/key.pem"}] [syncthing/pc/key.pem syncthing/notebook/key.pem] 0]
        ["missing without a host" [{module: a, entry: samba}] [samba] 0]
        ["not backed up yet" [{module: a, entry: wazuh-enrollment-password}] [] 1]
    ]

    for c in $cases {
        let found = declared-findings $c.declared $hosts $held
        let fails = $found | where level == fail | get text | parse --regex 'keys/(?<path>[^,]+),' | get path

        assert equal $fails $c.fails $"($c.name): fails"
        assert equal ($found | where level == note | length) $c.notes $"($c.name): notes"
        assert equal ($found | where level == ok) [] $"($c.name): nothing to report as ok"
    }
}

# every key the lab copies has a class, and a missing one fails the audit
def lab-sourced-cases []: nothing -> nothing {
    for path in $LAB_SOURCED { assert not equal (secret-class $path) "" $"($path) has no class" }
    assert equal (lab-sourced-findings $LAB_SOURCED) [] "lab-sourced: all held"

    let found = lab-sourced-findings ($LAB_SOURCED | where $it != samba-homelab)
    assert equal ($found | where level == fail | length) 1 "lab-sourced: a missing one"
    assert str contains $found.0.text samba-homelab "lab-sourced: names the missing key"
}

def main []: nothing -> nothing {
    class-cases
    declared-cases
    lab-sourced-cases
}
