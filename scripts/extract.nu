#!/usr/bin/env -S nu --no-config-file

use std/assert
const SCRIPTS = path self | path expand | path dirname
use ($SCRIPTS | path join lib usage.nu) [die]

const ENTRIES_MAX = 200_000
const TOTAL_MAX = 10GiB
const FILE_MAX = 2GiB
const BSDTAR_ROW = '^(?<mode>\S+)\s+\d+\s+\S+\s+\S+\s+(?<size>\d+)\s+\S+\s+\S+\s+\S+ (?<name>.*)$'
const SEVENZIP_LINK_KEYS = ["Symbolic Link" "Hard Link" "Link"]
const SEVENZIP_LINK_MODE = '(^|[\s_-])l[r-][w-][xsS-]'

def entries-check [entries: table]: nothing -> nothing {
    assert ($FILE_MAX <= $TOTAL_MAX) $"entries-check: one file may hold ($FILE_MAX), the whole archive only ($TOTAL_MAX)"
    if ($entries | is-empty) { error make {msg: "archive is empty"} }

    let unsafe = $entries | where {|e|
        let parts = $e.name | str replace --all '\' '/' | split row "/"
        $e.name == "" or $parts.0 == "" or ".." in $parts
    }

    if ($unsafe | is-not-empty) { error make {msg: $"unsafe archive path: ($unsafe.0.name)"} }
    let linked = $entries | where link
    if ($linked | is-not-empty) { error make {msg: $"links are not allowed in archives: ($linked.0.name)"} }

    let sizes = $entries.size | into filesize
    if ($entries | length) > $ENTRIES_MAX or ($sizes | any { $in > $FILE_MAX }) or ($sizes | math sum) > $TOTAL_MAX {
        error make {msg: "archive expansion exceeds safety limit"}
    }
}

def --wrapped sevenzip [...args: string]: nothing -> string {
    let run = do { ^7z ...$args } | complete
    if $run.exit_code != 0 { error make {msg: $"7z failed: ($run.stderr | str trim)"} }
    $run.stdout
}

def sevenzip-extract [archive: path, stage: path]: nothing -> nothing {
    if (which 7z | is-empty) { error make {msg: $"($archive): bsdtar cannot read it and 7z is not installed"} }

    sevenzip l -slt -- $archive | split row "\n----------\n" | get --optional 1 | default ""
    | split row "\n\n" | where $it != "" | each { lines | parse "{key} = {value}" | transpose -r -d }
    | each {|e| {
        name: $e.Path
        size: ($e.Size? | default 0 | into int)
        link: (($SEVENZIP_LINK_KEYS | any {|k| ($e | get --optional $k | default "") != "" })
            or ($e.Attributes? | default "") =~ $SEVENZIP_LINK_MODE)
    } }
    | entries-check $in
    sevenzip x -y $"-o($stage)" -- $archive | ignore
}

def stage-fill [archive: path, stage: path]: nothing -> nothing {
    let listing = do { ^bsdtar -tvf $archive } | complete
    if $listing.exit_code != 0 {
        sevenzip-extract $archive $stage
    } else {
        let rows = $listing.stdout | lines | where $it != ""
        let parsed = $rows | parse --regex $BSDTAR_ROW
        # a row the regex skips would also skip the size and count limits
        if ($parsed | length) != ($rows | length) { error make {msg: $"unreadable entries in the listing of ($archive)"} }

        $parsed
        | each {|e| {name: $e.name, size: $e.size, link: ($e.mode starts-with l or $e.name =~ " link to ")} }
        | into int size
        | entries-check $in
        if (do { ^bsdtar -xof $archive -C $stage } | complete).exit_code != 0 {
            ls --all $stage | each { rm --recursive --force $in.name } | ignore
            sevenzip-extract $archive $stage
        }
    }

    if (^find $stage "(" -type l -o -type f -links +1 ")" -print -quit | is-not-empty) {
        error make {msg: $"links are not allowed in archives: ($archive)"}
    }
}

# Extract an archive into a same-named directory and print its path; links, paths leaving it and bombs are refused.
def main [archive: path, destination?: path]: nothing -> nothing {
    let archive = $archive | path expand
    if ($archive | path type) != file { die --misuse $"not a regular file: ($archive)" }
    let base = $archive | path basename | str replace --regex '(\.tar\.(gz|bz2|xz|zst)|\.[^.]*)$' ''
    let root = $destination | default $env.PWD | path expand
    let dest = $root | path join $base
    if ($root | path type) != dir { die --misuse $"not a directory: ($root)" }
    if ($dest | path exists) { die $"destination already exists: ($dest)" }
    assert (($dest | path dirname) == $root) $"extract: ($dest) is not directly in ($root)"
    let stage = mktemp --directory --tmpdir-path $root .extract.XXXXXX
    try { stage-fill $archive $stage } catch {|err|
        rm --recursive --force $stage
        die $err.msg
    }

    let entries = ls --all $stage
    let roots = if ($entries | length) == 1 and $entries.0.type == dir { ls --all $entries.0.name } else { $entries }
    mkdir $dest
    if ($roots | is-not-empty) { mv ...$roots.name $dest }
    rm --recursive --force $stage

    print $dest
}
