#!/usr/bin/env -S nu --no-config-file
# runs as a transient unit: a closed reader ends it and ExecStopPost removes the test files

const PHASE_SECONDS = 8
const PARALLEL = 4
const CHUNK_MB = 4
const FILE_MB = 256
const SECTOR_BYTES = 512
const BYTES_PER_MB = 1_000_000
const UNIT_UNSAFE = '[''%$\\]'
const STAT_FIELD = {read: 2, write: 6}

const HERE = path self | path expand | path dirname
use std/assert
use ($HERE | path join lib shell.nu) [dir-create jobs-stop json-emit json-fail xdg-path]

def disk-root [dev: string]: nothing -> string {
    assert ($dev =~ '^[^/]+$') $"disk-root: '($dev)' is no block device name"
    let slave = glob $"/sys/class/block/($dev)/slaves/*" | sort | get --optional 0
    if $slave != null { return (disk-root ($slave | path basename)) }
    let node = $"/sys/class/block/($dev)"
    let disk = if ($node | path join partition | path exists) { $node | path expand | path dirname | path basename } else { $dev }
    assert ($disk != "block") $"disk-root: the partition ($dev) has no disk above it"
    $disk
}

def sectors [stat: path, phase: string]: nothing -> int {
    assert (($stat | path basename) == stat) $"sectors: ($stat) is no stat file"
    assert ($phase in $STAT_FIELD) $"sectors: ($phase) has no field"
    open --raw $stat | str trim | split row --regex '\s+' | get ($STAT_FIELD | get $phase) | into int
}

def dd-pass [phase: string, chunk: path, file: path]: nothing -> bool {
    assert ($file != $chunk) $"dd-pass: ($file) would be read and written at once"
    let args = if $phase == read { [$"if=($file)" of=/dev/null iflag=direct] } else { [$"if=($chunk)" $"of=($file)" oflag=direct conv=notrunc] }
    (^dd ...$args $"bs=($CHUNK_MB)M" status=none | complete).exit_code == 0
}

def phase-run [phase: string, chunk: path, files: list<path>, stat: path] {
    assert (($files | uniq | length) == $PARALLEL) $"phase-run: ($files | length) files for ($PARALLEL) workers"
    assert ($chunk not-in $files) $"phase-run: ($chunk) would be overwritten"
    let workers = $files | each {|file| job spawn { while (dd-pass $phase $chunk $file) {} } }
    let deadline = (date now) + ($PHASE_SECONDS * 1sec)

    mut before = sectors $stat $phase
    mut samples = 0
    mut baseline = {sectors: 0, time: (date now)}
    mut end_time = date now

    while (date now) < $deadline and (job list | where id in $workers | is-not-empty) {
        sleep 1sec

        let after = sectors $stat $phase
        $end_time = date now

        json-emit {$phase: ([0 ($after - $before)] | math max | $in * $SECTOR_BYTES / $BYTES_PER_MB | math round --precision 1)}

        $samples += 1
        if $samples == 1 { $baseline = {sectors: $after, time: $end_time} }
        $before = $after
    }

    if (jobs-stop $workers) < $PARALLEL { json-fail $"Disk ($phase) test failed before finishing" }
    if $samples > 1 {
        let seconds = ($end_time - $baseline.time) / 1sec
        let rate = if $seconds <= 0 or $before < $baseline.sectors { 0.0 } else {
            ($before - $baseline.sectors) * $SECTOR_BYTES / $BYTES_PER_MB / $seconds
        }
        assert ($rate >= 0) $"phase-run: ($phase) at ($rate) MB/s"
        json-emit {$phase: ($rate | math round --precision 1)}
    }
}

def "main measure" [run_dir: path, chunk: path] {
    assert ($FILE_MB mod $CHUNK_MB == 0) $"measure: ($FILE_MB) MB is no whole number of ($CHUNK_MB) MB chunks"
    assert (($run_dir | path type) == dir) $"measure: no dir ($run_dir)"
    assert (not ($chunk | str starts-with $run_dir)) $"measure: the source ($chunk) is on the disk under test"
    let target_dir = $run_dir | path dirname
    # btrfs appends the subvolume as [/name]
    let source = ^findmnt -no SOURCE --target $target_dir | complete | get stdout | str trim | split row "[" | first

    if not ($source | str starts-with /dev/) { json-fail $"Cannot find a disk behind ($target_dir)" }

    let dev = $source | path expand | path basename
    let stat = $"/sys/class/block/($dev)/stat"

    if not ($stat | path exists) { json-fail $"No I/O statistics for ($dev)" }

    let needed_mb = $PARALLEL * $FILE_MB * 2
    if (^df --output=avail -m $target_dir | lines | last | str trim | into int) < $needed_mb {
        json-fail $"Need at least ($needed_mb)MB free on ($target_dir)"
    }

    let disk = disk-root $dev
    let model = ^lsblk -dno MODEL $"/dev/($disk)" | complete | get stdout | str trim
    json-emit {disk: ($model | default --empty $disk)}

    ^dd if=/dev/urandom $"of=($chunk)" $"bs=($CHUNK_MB)M" $"count=($FILE_MB // $CHUNK_MB)" status=none

    let files = 0..<$PARALLEL | each { $run_dir | path join $"($in).dat" }
    let staged = $files | par-each { dd-pass write $chunk $in } | all { $in }

    if not $staged or (ls $files.0 | get 0.size) == 0B { json-fail $"Direct disk I/O is not available on ($target_dir)" }

    phase-run read $chunk $files $stat
    phase-run write $chunk $files $stat
}

def main [target_dir?: path] {
    if $target_dir != null and ($target_dir | path type) != dir {
        print --stderr "Usage: disk-speedtest.nu [target-dir]"
        exit 2
    }

    let target = $target_dir | default (xdg-path cache quickshell) | path expand
    # ExecStopPost quotes both paths for systemd, whose own escapes a path may not hold: its rm -rf would take another
    if $target =~ $UNIT_UNSAFE { error make {msg: $"disk-speedtest: systemd cannot quote ($target)"} }
    dir-create $target

    let run_dir = mktemp --directory --tmpdir-path $target disk-speedtest-XXXXXX
    let chunk = mktemp --tmpdir-path /dev/shm --suffix .src quickshell-disk-speedtest-XXXXXX
    ^chattr +C $run_dir | complete | ignore

    (exec systemd-run --user --wait --collect --pipe --quiet $"--property=ExecStopPost=/usr/bin/rm -rf '($run_dir)' '($chunk)'"
        $nu.current-exe --no-config-file $env.CURRENT_FILE measure $run_dir $chunk)
}
