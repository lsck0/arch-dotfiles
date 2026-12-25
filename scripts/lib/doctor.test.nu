#!/usr/bin/env -S nu --no-config-file
# Each check's level and wording, the lines sorted by what needs action, never a false untrusted_policy way through.
use ledger.nu [awaited-names]
use doctor.nu [
    luks-reports crash-reports packages-reports pending-reports doctor-lines units-owned stuck-candidates stuck-reports cores-reports
    BOOT_BARRIER FIREWALL_UNITS VAULT_MODULE_RECORD XDG_MODULE_RECORD
]
use online.nu [OFFLINE_PENDING DNS_TLS_PENDING PORTMASTER_PENDING]
use std/assert

const REPO = path self ../..
const UUID = "39244fe4-3a83-414e-aa5e-f1a17f10057d"

def luks-cases []: nothing -> nothing {
    let root = $"rd.luks.name=($UUID)=root root=/dev/mapper/root rw"

    let cases = [
        [name cmdline missing wants];
        ["no luks root" "root=/dev/nvme0n1p2 rw" [] []]
        ["no token asked" $"($root) rd.luks.options=tpm2-measure-pcr=yes,tries=0" [] [$"--fido2-device=auto /dev/disk/by-uuid/($UUID)"]]
        ["no options at all" $root [] ["passphrase alone"]]
        ["fido2 asked and found" $"($root) rd.luks.options=fido2-device=auto,tries=0" [] []]
        ["tpm2 asked and missed" $"($root) rd.luks.options=tpm2-device=auto,tries=0" [TPM2] ["no TPM2 token"]]
        ["a miss nobody asked for" $"($root) rd.luks.options=fido2-device=auto" [TPM2] []]
    ]

    for c in $cases {
        let got = luks-reports $c.cmdline $c.missing
        assert equal ($got | length) ($c.wants | length) $"luks ($c.name): ($got | to nuon)"

        for pair in ($got | zip $c.wants) {
            assert ($pair.0.level == "note" and ($pair.0.text | str contains $pair.1)) $"luks ($c.name): ($pair.0 | to nuon) lacks ($pair.1)"
        }
    }
}

def crash-cases [dir: path]: nothing -> nothing {
    let file = $dir | path join crash.json
    assert equal (crash-reports [$file] | get level) [ok] "crash: no record"
    {run: "20261113T000849-q7jb", command: sync, error: "first line\nsecond"} | save $file
    let got = crash-reports [$file ($dir | path join absent.json)]
    assert equal ($got | get level) [note] $"crash: ($got | to nuon)"
    assert ($got.0.text | str contains "dot sync crashed in run 20261113T000849-q7jb and has not gone through since: first line;") $got.0.text
    # another command's crash rides along under others: both are reported
    let earlier = {run: "20261113T000849-q7jb", command: sync, error: "first line"}
    {run: "20261113T010000-aaaa", command: apply, error: "boom", others: [$earlier]} | to json | save --force $file
    let both = crash-reports [$file] | get text
    assert equal ($both | length) 2 $"crash: ($both | to nuon)"
    for command in [apply sync] { assert ($both | any { str contains $"dot ($command) crashed" }) $"crash: ($both | to nuon)" }
}

def packages-cases []: nothing -> nothing {
    let built = "2026-11-14T03:00:00+00:00" | into datetime
    let after = "new-tool 2026-11-15T12:00:00+00:00"

    let cases = [
        [name missing recorded built levels];
        ["nothing missing" [] [$after] $built [ok]]
        ["missing, never asked of the mirror" [htop] [] $built [todo]]
        ["asked after the last build" [new-tool] [$after] $built [note]]
        ["no mirror database" [new-tool] [$after] null [todo]]
        ["one awaited, one not" [htop new-tool] [$after] $built [todo note]]
        ["a record of a name installed since" [htop] [$after] $built [todo]]
    ]

    for c in $cases {
        let got = packages-reports $c.missing (awaited-names $c.recorded $c.built)
        assert equal ($got | get level) $c.levels $"packages ($c.name): ($got | to nuon)"
    }

    let mixed = packages-reports [htop new-tool] (awaited-names [$after] $built)
    assert ($mixed.0.text | str contains htop) $"packages: the todo lacks the missing name: ($mixed.0.text)"
    assert not ($mixed.0.text | str contains new-tool) $"packages: the todo names an awaited package: ($mixed.0.text)"
    assert ($mixed.1.text | str contains new-tool) $"packages: the note lacks the awaited name: ($mixed.1.text)"
}

def units-cases []: nothing -> nothing {
    let cases = [
        [name unit owned];
        ["a named service" "kwalletd6.service" true]
        ["a systemd-run --scope" "run-p3772105-i3810015.scope" false]
        ["a systemd-run service" "run-u42.service" false]
        ["a systemd-run --unit name" "run-backup.service" true]
        ["a pid scope without its instance" "run-p3772105.scope" true]
    ]

    for c in $cases {
        assert equal ([$c.unit] | units-owned | is-not-empty) $c.owned $"units ($c.name)"
    }
}

def lines-cases []: nothing -> nothing {
    let records = [
        [level check text];
        [ok failures "none"] [todo config "apply pending"] [note luks "no token"] [FAIL units "failed: a"] [ok units "fine"]
    ]

    let got = doctor-lines $records
    assert equal ($got | first 5 | each { split row " " | first }) [FAIL todo note ok ok] "lines: what needs action comes first"
    assert equal ($got | get 3) "ok    failures   none" "lines: the checks of one level keep their order"
    assert equal ($got | last 2) ["" "1 FAIL, 1 todo, 1 note, 2 ok"] "lines: the count closes the list"
    assert equal (doctor-lines [] | last) "0 FAIL, 0 todo, 0 note, 0 ok" "lines: no check at all"
}

def stuck-cases []: nothing -> nothing {
    let listing = [
        "lsck0 millennium 3.6.3-1.6 [installed: 3.6.3_beta.1-1.5]"
        "lsck0 quickshell 0.3.2-2.13 [installed]"
        "extra quickshell 0.3.2-1 [installed: 0.3.2-2.13]"
        "core glibc 2.44-2 [installed: 2.44-1]"
        "extra htop 3.4-1"
    ] | str join "\n"

    assert equal (stuck-candidates $listing | get name) [millennium glibc] "stuck: an own build's name is no candidate"
    assert equal (stuck-reports [] | get level) [ok] "stuck: none"
    let got = stuck-reports [{name: millennium, repo: lsck0, version: 3.6.3-1.6, installed: 3.6.3_beta.1-1.5}]
    assert equal $got.0.level note "stuck: a note"
    assert ($got.0.text | str contains "millennium 3.6.3_beta.1-1.5 > lsck0 3.6.3-1.6") "stuck: names both versions"
}

def cores-cases []: nothing -> nothing {
    assert equal (cores-reports [] | get level) [ok] "cores: none"
    let got = cores-reports [{exe: /usr/bin/a, sig: 11} {exe: /usr/lib/b, sig: 6} {exe: /usr/lib/b, sig: 11}]
    assert equal $got.0.level note "cores: a note"
    assert ($got.0.text | str contains "b x2 a x1") "cores: most frequent first, basename only"
    let nix = cores-reports [{exe: /nix/store/qvf9xchmpyh320p0gsnrqsgwb65f99ha-graphviz-15.1.1/bin/dot, sig: 11}]
    assert ($nix.0.text | str contains "graphviz-15.1.1/dot x1") $"cores: a nix store program under its package: ($nix.0.text)"
}

def pending-cases []: nothing -> nothing {
    assert equal (pending-reports [] | get level) [ok] "pending: none"
    let offline = pending-reports [$"core/cli: ($OFFLINE_PENDING)" "core/tmux: waits on core/cli (pending)"]
    assert equal ($offline | get level) [note note] $"pending offline: ($offline | to nuon)"
    let blocked = pending-reports [$"core/cli: ($DNS_TLS_PENDING)" "core/tmux: waits on core/cli (pending)"]
    assert equal ($blocked | get level) [note note note] $"pending dot blocked: ($blocked | to nuon)"
    assert ($blocked | last | get text | str contains "allow tcp 853 out") $"pending dot blocked, no way through: ($blocked | to nuon)"
    assert not ($blocked.text | any { str contains "untrusted_policy" }) $"pending dot blocked names the policy: ($blocked | to nuon)"
    let filtered = pending-reports [$"desktop/obsidian: ($PORTMASTER_PENDING)" $"desktop/plasma: ($PORTMASTER_PENDING)"]
    assert equal ($filtered | get level) [note note note] $"pending portmaster: ($filtered | to nuon)"
    let way = $filtered | last | get text
    assert ($way | str contains "sudo systemctl stop portmaster.service && dot apply") $"pending portmaster, no way through: ($way)"
}

# A check asks for a unit or a module's record by name: with either renamed it says ok for ever.
def names-cases []: nothing -> nothing {
    for record in [($BOOT_BARRIER | path split) $VAULT_MODULE_RECORD $XDG_MODULE_RECORD] {
        let owner = $REPO | path join configs ...($record | skip 1 | drop 1) mod.nu
        assert ($owner | path exists) $"no module writes ($record | path join): ($owner) is gone"
    }

    for unit in [...$FIREWALL_UNITS.inbound $FIREWALL_UNITS.egress] {
        assert ($REPO | path join configs base nftables services $unit | path exists) $"firewall: base/nftables has no ($unit)"
    }
}

def main []: nothing -> nothing {
    let dir = mktemp --directory --tmpdir dot-doctor-test-XXXXXX
    names-cases
    luks-cases
    packages-cases
    units-cases
    lines-cases
    stuck-cases
    cores-cases
    pending-cases
    crash-cases $dir
    rm --recursive --force $dir
}
