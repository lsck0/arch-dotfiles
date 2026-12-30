#!/usr/bin/env -S nu --no-config-file
# Pinned keys land as 600 copies with their 644 public half, rekeyed only on change; none pinned names the backup. A
# wake asks for the disk passphrase until the disk unlocks, and names the step it stopped at.

use std/assert
use mod.nu [host-keys-install known-hosts-ed25519]
use checks.nu [stubs-save]

const KEYS = [ssh_host_ed25519_key ssh_host_ecdsa_key]

def keygen [file: path, type: string]: nothing -> nothing {
    rm --force $file $"($file).pub"
    ^ssh-keygen -q -t $type -N "" -C "" -f $file
    rm $"($file).pub"
}

def mode [file: path]: nothing -> string {
    ls --long $file | get 0.mode
}

# What install made of dest: each pinned key's copy is the source, 600, its .pub 644 and the source's public half.
def installed-check [what: string, src: path, dest: path]: nothing -> nothing {
    for k in $KEYS {
        let copy = $dest | path join $k
        assert ($copy | path exists) $"($what): ($k) not installed"
        assert equal (open --raw $copy) (open --raw ($src | path join $k)) $"($what): ($k) is not the pinned key"
        assert equal (mode $copy) "rw-------" $"($what): ($k) is (mode $copy)"
        assert equal (mode $"($copy).pub") "rw-r--r--" $"($what): ($k).pub is (mode $"($copy).pub")"

        let public = ^ssh-keygen -y -f ($src | path join $k) | str trim
        assert equal (open --raw $"($copy).pub" | str trim) $public $"($what): ($k).pub is not its public half"
    }
}

# The line built from the bare 32 bytes is the one ssh-keygen wrote.
def known-hosts-check [dir: path]: nothing -> nothing {
    let key = $dir | path join pinned_ed25519
    ^ssh-keygen -q -t ed25519 -N "" -C "" -f $key
    let blob = open --raw $"($key).pub" | str trim | split row " " | get 1
    let public = $blob | decode base64 | bytes at 19..
    assert equal (known-hosts-ed25519 192.0.2.1 "2223" $public) $"[192.0.2.1]:2223 ssh-ed25519 ($blob)\n" "known_hosts line"
}

# host-await against a stub host that unlocks in session `unlocks_at` (0: never) and whose sshd then answers if `boots`.
def await-run [dir: path, unlocks_at: int, boots: bool, prompt: bool, flags: list<string>]: nothing -> record {
    let world = mktemp --directory --tmpdir-path $dir
    let state = $world | path join state
    mkdir $state
    if $prompt { touch ($state | path join locked) }
    stubs-save ($world | path join bin) {
        knock: "#!/bin/sh\nexit 0"
        nc: '#!/bin/sh
for port; do :; done
case $port in 2223) test -e "$STATE/locked" ;; *) test -e "$STATE/up" ;; esac'
        ssh: '#!/bin/sh
echo "$*" >>"$STATE/sessions"
[ "$(wc -l <"$STATE/sessions")" -eq "$UNLOCKS_AT" ] || exit 0
rm "$STATE/locked"
if [ -n "$BOOTS" ]; then touch "$STATE/up"; fi'
    }
    let script = $world | path join await.nu
    let wake = $env.FILE_PWD | path join scripts wake.nu
    let config = {host: "192.0.2.1", port: 2222, knock: [1], unlock_port: 2223}
    $"use ($wake) [host-await]\ndef main [] { host-await ($config | to nuon) --interval 1ms ($flags | str join ' ') }\n" | save $script

    let run = with-env {
        PATH: ([($world | path join bin)] ++ $env.PATH), STATE: $state, UNLOCKS_AT: ($unlocks_at | into string)
        BOOTS: (if $boots { "1" } else { "" })
    } { ^$nu.current-exe --no-config-file $script | complete }
    let log = $state | path join sessions
    {exit_code: $run.exit_code, stderr: $run.stderr, sessions: (if ($log | path exists) { open --raw $log | lines } else { [] })}
}

def await-check [dir: path]: nothing -> nothing {
    let ask = [--unlock-interactive]
    let cases = [
        [what unlocks_at boots prompt flags exit sessions says];
        ["first session unlocks" 1 true true $ask 0 1 ""]
        ["a session that ends early is asked again" 2 true true $ask 0 2 "asking again"]
        ["never unlocked" 0 false true $ask 1 5 "still locked"]
        ["unlocked, no sshd" 1 false true $ask 1 1 "disk is unlocked, but sshd on port 2222"]
        ["never up" 0 false false $ask 1 0 "did not come up"]
        ["nobody to ask" 0 false true [] 1 0 "waits for its disk passphrase"]
    ]

    # each a process of its own that mostly waits
    $cases | par-each {|c|
        let run = await-run $dir $c.unlocks_at $c.boots $c.prompt $c.flags
        assert equal $run.exit_code $c.exit $"($c.what): ($run.stderr)"
        assert equal ($run.sessions | length) $c.sessions $"($c.what): sessions"
        assert ($run.stderr | str contains $c.says) $"($c.what): ($run.stderr)"
        assert ($run.sessions | all { str contains "StrictHostKeyChecking=yes" }) $"($c.what): an unpinned host key was taken"
    } | ignore
}

def main [] {
    if (which ssh-keygen install | length) < 2 { print --stderr "ssh.test: skipped: needs ssh-keygen and install"; return }

    let dir = mktemp --directory --tmpdir dot-ssh-test-XXXXXX
    let src = $dir | path join pinned
    let dest = $dir | path join etc-ssh
    let backup = $dir | path join backup

    mkdir $src $dest
    keygen ($src | path join ssh_host_ed25519_key) ed25519
    keygen ($src | path join ssh_host_ecdsa_key) ecdsa

    known-hosts-check $dir
    await-check $dir

    let first = host-keys-install $src $dest $backup
    assert ($first.rekeyed and $first.note == null) $"first pin: ($first | to nuon)"
    installed-check "first pin" $src $dest

    let again = host-keys-install $src $dest $backup
    assert not $again.rekeyed "unchanged keys rekeyed"

    # sshd's own generated key under a pinned name is replaced
    keygen ($dest | path join ssh_host_ecdsa_key) ecdsa
    let changed = host-keys-install $src $dest $backup
    assert $changed.rekeyed "a changed key did not rekey"
    installed-check "changed key" $src $dest

    let none = $dir | path join none
    mkdir $none

    let cases = [
        [what backup note];
        ["none pinned, unlocked" $backup true]
        ["none pinned, locked" null false]
    ]

    for c in $cases {
        let r = host-keys-install $none $dest $c.backup

        assert not $r.rekeyed $"($c.what): rekeyed"
        assert equal ($r.note != null) $c.note $"($c.what): note ($r.note | to nuon)"
        assert (not $c.note or ($r.note | str contains $"mkdir -p ($backup)")) $"($c.what): the note names no backup: ($r.note)"
    }

    # sshk's help, which a wrapped main gets as a glob, answers with its usage instead of a conversion error
    let repo = $env.FILE_PWD | path join .. .. .. | path expand
    let sshk = $dir | path join sshk
    open --raw ($env.FILE_PWD | path join scripts sshk.nu)
    | str replace --all "@DOTFILES@" $repo | str replace --all "@PORT@" "2222" | str replace --all "@KNOCK@" "1 2 3"
    | save $sshk

    for flag in [--help -h] {
        let r = ^$nu.current-exe --no-config-file -I ($repo | path join scripts lib) $sshk $flag | complete

        assert ($r.exit_code == 0 and ($r.stdout | str starts-with "usage: sshk")) $"sshk ($flag): ($r.stderr | str trim)"
    }

    rm --recursive --force $dir
}
