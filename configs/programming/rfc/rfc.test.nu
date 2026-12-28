#!/usr/bin/env -S nu --no-config-file
# rfc.nu over a scratch data dir, with an rsync that copies a fixture: nothing reaches the network.

use std/assert
use ../../../scripts/lib/checks.nu [stubs-save]
use scripts/rfc.nu [index-parse]

const RFC = path self scripts/rfc.nu
const INDEX = "
RFC INDEX
-------------

0014 Not Issued.

8446 The Transport Layer Security (TLS) Protocol Version 1.3. E.
     Rescorla. August 2018. (Format: TXT, HTML) (Obsoleted by RFC9846)
     (Status: PROPOSED STANDARD) (DOI: 10.17487/RFC8446)
"

def main [] {
    let entries = $INDEX | index-parse
    assert equal ($entries | get number) [14 8446]
    assert equal $entries.1.text ("The Transport Layer Security (TLS) Protocol Version 1.3. E. Rescorla. August 2018. "
        + "(Obsoleted by RFC9846) (Status: PROPOSED STANDARD)")

    let root = mktemp --directory --tmpdir dot-rfc-test-XXXXXX
    let dir = $root | path join data rfc
    let bin = $root | path join bin
    mkdir $bin
    $INDEX | save ($root | path join index)
    # the last argument is the mirror
    let rsync = $'for d; do :; done; echo run >> "($root)/runs"; cp "($root)/index" "$d/rfc-index.txt"; echo TLS > "$d/rfc8446.txt"'
    stubs-save $bin {rsync: $rsync} --shebang "#!/bin/sh"
    let scratch = {XDG_DATA_HOME: ($root | path join data), PATH: ($env.PATH | prepend $bin)}
    let rfc = {|words| with-env $scratch { ^$RFC ...$words } | complete }
    let runs = {|| open --raw ($root | path join runs) | lines | length }

    assert ((do $rfc [8446]).exit_code != 0) "a missing mirror passes"
    mkdir $dir
    "mine" | save ($dir | path join notes.txt)
    # the outcome, not the message: nu wraps an error at a width of its own
    assert ((do $rfc [sync]).exit_code != 0) "a sync takes over a dir with other files"
    assert equal (open --raw ($dir | path join notes.txt)) "mine" "a refused sync touched files that are not its own"
    rm ($dir | path join notes.txt)

    let first = do $rfc [sync --age-days 30]
    assert equal $first.exit_code 0 $first.stderr
    do $rfc [sync --age-days 30]
    assert equal (do $runs) 1 "a fresh mirror is synced again"
    "2020-01-01T00:00:00+00:00" | save --force ($dir | path join .mirror)
    do $rfc [sync --age-days 30]
    assert equal (do $runs) 2 "an old mirror is not synced"

    for words in [[8446] [RFC8446] [rfc "8446"]] { assert equal (do $rfc $words).stdout "TLS\n" $"rfc ($words | str join ' ')" }
    assert ((do $rfc [tls 1.3]).stdout | str starts-with "8446\t") "the search misses a title"
    assert ((do $rfc [9999]).exit_code != 0) "an unknown number passes"
    rm --recursive --force $root
}
