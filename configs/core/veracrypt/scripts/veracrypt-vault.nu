#!/usr/bin/env -S nu --no-config-file

use std/assert

const SIZE_DEFAULT = "1G"
const SIZE_SHAPE = '^(max|[1-9][0-9]*([KMGT](iB)?)?)$'

def container []: nothing -> path {
    let file = $nu.home-dir | path join sync vault.hc
    # the two names .stignore keeps back
    assert ("vendor" not-in ($file | path split)) $"syncthing would skip the vault: ($file)"
    assert (".identity" not-in ($file | path split)) $"syncthing would skip the vault: ($file)"
    $file
}
def mountpoint []: nothing -> path {
    let dir = $nu.home-dir | path join vault
    assert not ($dir | str starts-with $"(container | path dirname)/") $"syncthing would copy the open vault: ($dir)"
    assert not ((container) | str starts-with $"($dir)/") $"the mounted vault would hide its own container: ($dir)"
    $dir
}

def mounted []: nothing -> bool {
    assert (mountpoint | str starts-with "/") $"(mountpoint) depends on the directory this runs in"
    let status = do { ^mountpoint --quiet (mountpoint) } | complete | get exit_code
    # 1 and 32 are its two ways to say no
    if $status not-in [0 1 32] { error make {msg: $"mountpoint cannot tell whether (mountpoint) is mounted, exit ($status)"} }
    $status == 0
}
def main []: nothing -> nothing {
    assert ($SIZE_DEFAULT =~ $SIZE_SHAPE) $"the default size ($SIZE_DEFAULT) would be refused"
    assert not ("1 G" =~ $SIZE_SHAPE) "a size with a space would reach veracrypt"
    assert not ("0" =~ $SIZE_SHAPE) "an empty container would be asked for"
    print --stderr $"usage: veracrypt-vault create [size]|mount|umount|dismount|status
  create [size]  create (container) \(default ($SIZE_DEFAULT)\), prompts for password
  mount          mount (container) at (mountpoint), prompts for password
  umount         dismount (mountpoint) \(alias: dismount\)
  status         list mounted VeraCrypt volumes"
    exit 2
}

def "main create" [size?: string]: nothing -> nothing {
    if (container | path exists) {
        print --stderr $"refusing to create: (container) already exists"
        exit 1
    }

    let size = $size | default $SIZE_DEFAULT
    # said now, not after the password was typed twice
    if not ($size =~ $SIZE_SHAPE) { error make {msg: $"no size: ($size), wants a number with K, M, G or T, or max"} }
    if not (container | path dirname | path exists) { error make {msg: $"no (container | path dirname) to create the vault in"} }
    (^veracrypt --text --create (container) $"--size=($size)" --encryption=AES --hash=SHA-512 --filesystem=ext4
        --volume-type=normal --pim=0 --keyfiles= --random-source=/dev/urandom)
    if not (container | path exists) { error make {msg: $"veracrypt reported success and left no (container)"} }
    print --stderr $"created (container) \(($size)\); mount it with: veracrypt-vault mount"
}

def "main mount" []: nothing -> nothing {
    if not (container | path exists) { error make {msg: $"no vault at (container), create it with: veracrypt-vault create"} }
    if (mounted) { error make {msg: $"something is mounted at (mountpoint) already"} }
    mkdir (mountpoint)
    # timestamp: the container's mtime moves with a write, the only change syncthing sees on a fixed-size file
    ^veracrypt --text --mount (container) (mountpoint) --pim=0 --keyfiles= --protect-hidden=no --mount-options=timestamp
    if not (mounted) { error make {msg: $"veracrypt reported success, but nothing is mounted at (mountpoint)"} }
    print --stderr $"mounted at (mountpoint)"
}

def "main umount" []: nothing -> nothing {
    ^veracrypt --text --dismount (mountpoint)
    if (mounted) { error make {msg: $"veracrypt reported success, but (mountpoint) is still mounted"} }
    print --stderr $"dismounted (mountpoint)"
}

def "main dismount" []: nothing -> nothing { main umount }

# List the mounted volumes; nothing mounted is a state, not the error veracrypt exits 1 with.
def "main status" []: nothing -> nothing {
    let listed = do { ^veracrypt --text --list } | complete
    let out = $listed.stdout + $listed.stderr | str trim

    if $out == "" { error make {msg: $"veracrypt exited ($listed.exit_code) without a word"} }
    if $listed.exit_code == 0 {
        print $out
    } else if (mounted) {
        error make {msg: $"(mountpoint) is mounted, but veracrypt lists no volume: ($out)"}
    } else if ($out | str contains "No volumes mounted") {
        print "no volumes mounted"
    } else {
        print --stderr $out
        exit 1
    }
}
