#!/usr/bin/env -S nu --no-config-file
# rfc.nu and docs.nu over a scratch data dir, with an rsync and a curl that copy fixtures: nothing reaches the network.

use std/assert
use ../../../scripts/lib/checks.nu [stubs-save]
use scripts/rfc.nu [index-parse]
use scripts/docs.nu [edition-newest nist-docs zims-newest]

const RFC = path self scripts/rfc.nu
const DOCS = path self scripts/docs.nu
const SPECS = path self config/specs.nuon
# the url comes last, the target after --output: pdfs, one that is an error page, and an unchanged one once served
const CURL = '
while [ $# -gt 1 ]; do
  case $1 in --output) out=$2; shift ;; --etag-save) tag=$2; shift ;; --etag-compare) seen=1; shift ;; esac
  shift
done
echo "$1" >> "$ROOT/fetched"
if [ -f "$ROOT/down" ]; then echo "curl: (6) no network" >&2; exit 6; fi
case $1 in
  *ecma-262/) echo "<a href=\"https://x.test/ECMA-262_9th_edition_june.pdf\"><a href=\"https://x.test/ECMA-262_17th_edition_june.pdf\">" > "$out" ;;
  */ecma-*/) n=${1%/}; n=${n##*-}; echo "<a href=\"https://x.test/ECMA-${n}_2nd_edition_june.pdf\">" > "$out" ;;
  *vkspec.pdf) echo "<html>busy</html>" > "$out" ;;
  *) [ -n "$seen" ] && exit 0; echo "%PDF-1.7 $1" > "$out"; [ -n "$tag" ] && echo tag > "$tag"; exit 0 ;;
esac'
const INDEX = "
RFC INDEX
-------------

0014 Not Issued.

8446 The Transport Layer Security (TLS) Protocol Version 1.3. E.
     Rescorla. August 2018. (Format: TXT, HTML) (Obsoleted by RFC9846)
     (Status: PROPOSED STANDARD) (DOI: 10.17487/RFC8446)
"

def parsers []: nothing -> nothing {
    let page = [9th 17th 5.1 1st] | each { $'<a href="https://x.test/E-1_($in)_edition_june.pdf">' } | str join "\n"
    assert equal ($page | edition-newest "E-1_.*[.]pdf") "https://x.test/E-1_17th_edition_june.pdf"
    assert (try { $page | edition-newest "E-2_.*[.]pdf"; false } catch { true }) "a page without the document passes"

    let listing = [c_2026-07 c_2026-10 c_2026-08 cpp_2025-01] | each { $'<a href="devdocs_en_($in).zim">x</a>' } | str join "\n"
    assert equal ($listing | zims-newest | get file | sort) [devdocs_en_c_2026-10.zim devdocs_en_cpp_2025-01.zim]

    let row = {Stage: Final, Series: FIPS, PubID: "NIST  FIPS 199", Title: "Security", URL: "https://x.test/a/NIST.FIPS.199.pdf"}
    let rows = [$row ($row | merge {Stage: "Public Draft"}) ($row | merge {Series: "ITL Bulletin"}) ($row | merge {URL: "https://doi.org/1"})
        ($row | merge {Series: SP, URL: "https://x.test/a/NIST.SP.1800-11.pdf"})]
    assert equal ($rows | nist-docs | select name title) [[name title]; [NIST.FIPS.199 "NIST FIPS 199 Security"]]
}

def docs-cases [root: path, bin: path]: nothing -> nothing {
    let dir = $root | path join data docs specs
    assert not ($dir | path exists) "docs-cases: starts with a mirror"
    stubs-save $bin {
        curl: $CURL, pdfinfo: 'echo "Title:   My  title"', pdftotext: 'echo "words of $2" > "$3"', xdg-open: ':'
    } --shebang "#!/bin/sh"
    let scratch = {XDG_DATA_HOME: ($root | path join data), ROOT: $root, PATH: ($env.PATH | prepend $bin)}
    let docs = {|words| with-env $scratch { ^$DOCS ...$words } | complete }
    let fetched = {|| let file = $root | path join fetched; if ($file | path exists) { open --raw $file | lines | length } else { 0 } }
    let wanted = open $SPECS

    assert (($wanted | get name | uniq) == ($wanted | get name)) "two specs share a name"
    assert ((do $docs [vulkan]).exit_code != 0) "a search before any sync passes"
    mkdir $dir
    "mine" | save ($dir | path join notes.txt)
    assert ((do $docs [sync specs]).exit_code != 0) "a sync takes over a dir with other files"
    assert equal (do $fetched) 0 "a refused sync fetched"
    rm ($dir | path join notes.txt)

    let first = do $docs [sync specs]
    assert equal $first.exit_code 0 $first.stderr
    assert ($first.stderr | str contains "specs/vulkan:") "an error page in place of a pdf is not reported"
    assert not ($dir | path join vulkan.pdf | path exists) "an error page was filed as a pdf"
    assert equal (ls ($dir | path join "*.pdf" | into glob) | length) (($wanted | length) - 1)
    assert (open --raw ($dir | path join ecma-262.pdf) | str contains "17th") "an older edition was taken"

    let before = do $fetched
    do $docs [sync specs --age-days 30]
    assert equal (do $fetched) $before "a fresh collection is synced again"
    # unchanged on the server: the copies stay, what no row names goes
    "old" | save ($dir | path join gone.pdf)
    mkdir ($dir | path join tmp.killed)
    do $docs [sync specs]
    assert (open --raw ($dir | path join elf.pdf) | str starts-with "%PDF") "an unchanged pdf was emptied"
    assert not ($dir | path join gone.pdf | path exists) "a dropped doc stays"
    assert not ($dir | path join tmp.killed | path exists) "a killed sync's leftovers stay"

    touch ($root | path join down)
    assert ((do $docs [sync specs]).exit_code != 0) "a dead network passes"
    assert ($dir | path join elf.pdf | path exists) "a dead network cost the local copy"
    rm ($root | path join down)

    assert ((do $docs [transaction no such]).stdout | str trim | is-empty) "a search finds what is not there"
    assert ((do $docs [risc-v sbi]).stdout | str starts-with "specs/riscv-sbi\t") "the search misses a title"
    assert ((do $docs [grep "words of .*elf.pdf"]).stdout | str contains "elf.txt:1:") "the text search misses"

    let pdf = $root | path join "802.3 (2022).pdf"
    "%PDF-1.7" | save $pdf
    assert equal (do $docs [add $pdf]).stdout "own/802.3-2022: My title\n"
    assert ((do $docs [add $DOCS]).exit_code != 0) "a script was filed as a pdf"
    do $docs [sync specs]
    assert ((do $docs [my title]).stdout | str starts-with "own/802.3-2022\t") "a sync lost what was filed by hand"
}

def main [] {
    parsers
    let entries = $INDEX | index-parse
    assert equal ($entries | get number) [14 8446]
    assert equal $entries.1.text ("The Transport Layer Security (TLS) Protocol Version 1.3. E. Rescorla. August 2018. "
        + "(Obsoleted by RFC9846) (Status: PROPOSED STANDARD)")

    let root = mktemp --directory --tmpdir dot-docs-test-XXXXXX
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
    docs-cases $root $bin
    rm --recursive --force $root
}
