#!/usr/bin/env -S nu --no-config-file
# Technical docs, offline: `docs vulkan` finds and opens one, `docs grep <words>` searches their text, `docs dev [words]`
# opens DevDocs in the browser, `docs add <pdf>` files one by hand, `docs sync` updates the collections.

const REPO = path self | path expand | path dirname --num-levels 5
use std/assert
use ($REPO | path join scripts lib state.nu) [xdg dir-create save-atomic tmp-dir-run unit-active]

const RFC = path self | path expand | path dirname | path join rfc.nu
const SPECS = path self | path expand | path dirname --num-levels 2 | path join config specs.nuon
const NIST_INDEX = "https://csrc.nist.gov/files/pubs/shared/docs/NIST-Cybersecurity-Publications.xlsx"
const NIST_SERIES = [FIPS SP]
# the practice guides: vendors' products set up in a lab, no standards, and most of the series' gigabytes
const NIST_SKIPPED = '/NIST[.]SP[.]1800-'
const DEVDOCS = "https://download.kiwix.org/zim/devdocs/"
# ieee's terms allow one personal copy of each, and no robot to fetch it: the page is opened, `docs add` files the pdf
const IEEE = "https://ieeexplore.ieee.org/browse/standards/get-program/page"
const COLLECTIONS = [rfc specs nist devdocs]
# filed by hand: no sync touches it
const OWN = "own"
const INDEX = "index.nuon"
# marks a dir as a mirror, which a sync may prune, and holds the time of the last whole one
const MARK = ".mirror"
const PDF_MAGIC = 0x[25 50 44 46 2D]
const TRANSFER_MAX_S = 1800
const SERVE_UNIT = "docs-serve"
const SERVE_PORT = 8089
const SERVE_HOURS = 8

def fail [message: string]: nothing -> error {
    assert ($message != "") "fail: nothing said"
    assert ($message !~ '^docs:') $"fail: ($message) names the command twice"
    error make --unspanned {msg: $"docs: ($message)"}
}

def collection-dir [name: string]: nothing -> path {
    assert ($name in ($COLLECTIONS | append $OWN)) $"collection-dir: ($name) is no collection"
    assert ($name !~ '/') $"collection-dir: ($name) leaves the docs"
    if $name == rfc { xdg data rfc } else { xdg data docs $name }
}

def index-read [name: string]: nothing -> list<any> {
    assert ($name != rfc) "index-read: rfc has the publisher's own index"
    assert ($INDEX ends-with ".nuon") $"index-read: ($INDEX) opens as text"
    let file = collection-dir $name | path join $INDEX
    if ($file | path exists) { open $file } else { [] }
}

def index-save [name: string, rows: list<any>]: nothing -> nothing {
    assert (($rows | get name | uniq | length) == ($rows | length)) $"index-save: two docs of ($name) share a name"
    assert ($rows | all { $in.title !~ '[\t\n]' }) $"index-save: a title of ($name) of two rows or columns in the search"
    $rows | select name title file | to nuon --indent 2 | save-atomic (collection-dir $name | path join $INDEX)
}

def is-pdf [file: path]: nothing -> bool {
    assert ($file != "") "is-pdf: no file named"
    assert (($PDF_MAGIC | bytes length) == 5) "is-pdf: compares five bytes"
    ($file | path type) == file and (open --raw $file | into binary | first 5) == $PDF_MAGIC
}

def fetch [url: string, file: path, ...flags: string]: nothing -> nothing {
    assert ($url starts-with "https://") $"fetch: ($url) is not https"
    assert ("--output" not-in $flags) "fetch: a second output takes the first's place"
    let run = (^curl --fail --location --silent --show-error --proto "=https" --retry 2 --max-time $TRANSFER_MAX_S
        ...$flags --output $file -- $url | complete)
    if $run.exit_code != 0 { error make --unspanned {msg: ($run.stderr | str trim | lines | append $"curl left ($run.exit_code)" | first)} }
}

# The link of a page that matches and names the highest edition, a "17th" over a "9th".
export def edition-newest [pick: string]: string -> string {
    assert ($pick ends-with "pdf") $"edition-newest: ($pick) picks no pdf"
    assert ($pick !~ '^https?:') $"edition-newest: ($pick) is a page, not a pattern"
    let links = $in | parse --regex 'href="(?<url>https://[^"]+)"' | get url | where $it =~ $pick | uniq
    if ($links | is-empty) { error make --unspanned {msg: $"no link matches ($pick)"} }
    let edition = '_(?<n>\d+(?:\.\d+)?)(?:st|nd|rd|th)?_edition'
    $links | sort-by {|url| $url | parse --regex $edition | get --optional 0.n | default "0" | into float } | last
}

# The text `docs grep` reads, beside its pdf.
def text-extract [pdf: path]: nothing -> nothing {
    assert ($pdf ends-with ".pdf") $"text-extract: ($pdf) is no pdf"
    assert ($pdf starts-with "/") $"text-extract: ($pdf) could read as a flag"
    ^pdftotext -layout $pdf ($pdf | str replace --regex '[.]pdf$' ".txt") | complete | ignore
}

# One pdf, replaced only by a whole, newer one: a server's error page never lands in its place.
def pdf-sync [dir: path, doc: record]: nothing -> nothing {
    assert ($doc.name =~ '^[A-Za-z0-9][A-Za-z0-9._-]*$') $"pdf-sync: ($doc.name) is no plain file name"
    assert ($doc.file ends-with ".pdf") $"pdf-sync: ($doc.file) is no pdf, its text would replace it"
    let file = $dir | path join $doc.file
    let etag = $dir | path join $".($doc.name).etag"
    if $doc.fixed and ($file | path exists) { return }

    tmp-dir-run --parent $dir {|tmp|
        let url = if $doc.pick == null { $doc.url } else {
            let page = $tmp | path join page
            fetch $doc.url $page
            open --raw $page | into binary | decode utf-8 | edition-newest $doc.pick
        }
        let next = $tmp | path join next
        let tag = $tmp | path join etag
        let known = if ($file | path exists) and ($etag | path exists) { ["--etag-compare" $etag] } else { [] }
        fetch $url $next "--etag-save" $tag ...$known
        # 304: unchanged, nothing was sent
        if not ($next | path exists) or (ls $next | get 0.size) == 0B { return }
        if not (is-pdf $next) { error make --unspanned {msg: $"($url) sent no pdf"} }
        ^mv --force $next $file
        if ($tag | path exists) { ^mv --force $tag $etag }
        text-extract $file
    }
}

# Syncs each doc; one that fails keeps its old copy and is reported. Returns those now here.
def docs-each [name: string, docs: list<any>, sync: closure]: nothing -> list<any> {
    assert ($docs | is-not-empty) $"docs-each: ($name) lists nothing, every local copy would be pruned"
    assert ("file" in ($docs | columns)) $"docs-each: ($name) does not say where its docs land"
    let dir = collection-dir $name
    let live = is-terminal --stderr
    let failed = $docs | enumerate | each {|row|
        if $live { print --stderr --no-newline $"\r(ansi erase_entire_line)($name) ($row.index + 1)/($docs | length) ($row.item.name)" }
        try { do $sync $row.item; null } catch {|err| {name: $row.item.name, cause: $err.msg} }
    } | compact
    if $live { print --stderr --no-newline $"\r(ansi erase_entire_line)" }

    for f in $failed { print --stderr $"docs: ($name)/($f.name): ($f.cause)" }
    if ($failed | length) == ($docs | length) { fail $"($name): nothing could be fetched" }
    $docs | where {|doc| $dir | path join $doc.file | path exists }
}

def pdfs-sync [name: string, docs: list<any>]: nothing -> list<any> {
    assert ($docs | all { $in.url starts-with "https://" }) $"pdfs-sync: a doc of ($name) without its address"
    assert ("file" not-in ($docs | columns)) $"pdfs-sync: ($name) names files, they come from the names"
    let dir = collection-dir $name
    docs-each $name ($docs | insert file {|doc| $"($doc.name).pdf" }) {|doc| pdf-sync $dir $doc }
}

# NIST's own list; a final publication never changes under its url.
export def nist-docs []: table -> list<any> {
    let docs = $in | where Stage == Final and Series in $NIST_SERIES and URL =~ '(?i)^https://.*[.]pdf$' and URL !~ $NIST_SKIPPED | each {|row|
        {
            name: ($row.URL | url parse | get path | path basename | str replace --regex '(?i)[.]pdf$' "")
            title: $"($row.PubID) ($row.Title)", url: $row.URL, pick: null, fixed: true
        }
    } | update title { str replace --all --regex '\s+' " " } | uniq-by name
    assert ($docs | is-not-empty) "nist-docs: the list's columns or series are named otherwise now"
    assert ($docs | all { $in.fixed }) "nist-docs: every sync would ask for three hundred files again"
    $docs
}

def nist-sync []: nothing -> list<any> {
    assert ($NIST_INDEX ends-with ".xlsx") "nist-sync: the list would not open as a table"
    assert ($NIST_SERIES | is-not-empty) "nist-sync: no series wanted"
    let docs = tmp-dir-run {|tmp|
        let list = $tmp | path join list.xlsx
        fetch $NIST_INDEX $list
        open $list | values | first | nist-docs
    }
    pdfs-sync nist $docs
}

# The newest file of each set in the download directory's listing.
export def zims-newest []: string -> list<any> {
    let zims = $in | parse --regex 'href="(?<file>devdocs_en_(?<set>[A-Za-z0-9._+-]+)_(?<month>\d{4}-\d{2})[.]zim)"'
        | group-by set | values | each { sort-by month | last }
    assert ($zims | all { $in.file !~ '/' }) "zims-newest: a file outside the collection"
    assert ($zims | is-not-empty) "zims-newest: the listing looks different now"
    $zims | each {|zim| {name: $zim.set, title: $"DevDocs ($zim.set | str replace --all '-' ' ')", file: $zim.file} }
}

def zim-sync [dir: path, doc: record]: nothing -> nothing {
    assert ($doc.file ends-with ".zim") $"zim-sync: ($doc.file) is no zim"
    assert ($doc.file !~ '/') $"zim-sync: ($doc.file) lands outside the collection"
    let file = $dir | path join $doc.file
    if ($file | path exists) { return }
    tmp-dir-run --parent $dir {|tmp|
        let next = $tmp | path join zim
        let sum = $tmp | path join sum
        fetch $"($DEVDOCS)($doc.file)" $next
        fetch $"($DEVDOCS)($doc.file).sha256" $sum
        let want = open --raw $sum | into binary | decode utf-8 | split row " " | first
        if (open --raw $next | into binary | hash sha256) != $want { error make --unspanned {msg: "its checksum does not match"} }
        ^mv --force $next $file
    }
}

def devdocs-sync []: nothing -> list<any> {
    assert ($DEVDOCS ends-with "/") "devdocs-sync: a file's name would join the directory's"
    let docs = tmp-dir-run {|tmp|
        let page = $tmp | path join page
        fetch $DEVDOCS $page
        open --raw $page | into binary | decode utf-8 | zims-newest
    }
    let dir = collection-dir devdocs
    let here = docs-each devdocs $docs {|doc| zim-sync $dir $doc }
    # a set whose new file failed keeps last month's
    let kept = index-read devdocs | where {|old| $old.name not-in $here.name and ($dir | path join $old.file | path exists) }
    assert ($kept | all { $in.name not-in $here.name }) "devdocs-sync: a set listed twice"
    $here ++ $kept
}

def collection-sync [name: string, age_days: any]: nothing -> nothing {
    let dir = collection-dir $name
    assert ($name not-in [rfc $OWN]) $"collection-sync: ($name) is not this command's to prune"
    assert ($MARK starts-with ".") "collection-sync: the mark would count as a doc"
    let mark = $dir | path join $MARK
    let last = try { open --raw $mark | str trim | into datetime } catch { null }
    if $age_days != null and $last != null and (date now) - $last < ($age_days * 1day) { return }

    dir-create $dir
    if not ($mark | path exists) {
        if (ls --all $dir | is-not-empty) { fail $"($dir) holds other files, which a sync would delete" }
        "" | save-atomic $mark
    }
    # what a sync killed midway was fetching
    for left in (ls --short-names $dir | where type == dir and name starts-with "tmp.") { rm --recursive ($dir | path join $left.name) }

    let docs = match $name {
        specs => { pdfs-sync specs (open $SPECS | insert fixed false) }
        nist => { nist-sync }
        devdocs => { devdocs-sync }
    }

    index-save $name $docs
    let keep = [$MARK $INDEX] ++ $docs.file ++ ($docs.file | str replace --regex '[.]pdf$' ".txt") ++ ($docs.name | each { $".($in).etag" })
    for entry in (ls --all --short-names $dir | where type == file and name not-in $keep) { rm ($dir | path join $entry.name) }
    date now | format date "%+" | save-atomic $mark
}

def docs-all []: nothing -> list<any> {
    assert ($OWN not-in $COLLECTIONS) "docs-all: a sync would prune what was filed by hand"
    [$OWN specs nist] | each {|name|
        let dir = collection-dir $name
        index-read $name | each {|doc| {id: $"($name)/($doc.name)", title: $doc.title, file: ($dir | path join $doc.file)} }
    } | flatten
}

def browse [target: string]: nothing -> nothing {
    assert ($target =~ '^(https?://|/)') $"browse: ($target) is neither a page nor a file"
    assert ($target !~ '\n') "browse: two targets"
    ^xdg-open $target o+e> /dev/null
}

# Finds a doc by its title and opens it; piped, the matches as id, title and file.
def main [...query: string] {
    let docs = docs-all
    if ($docs | is-empty) { fail "nothing here yet, run `docs sync`" }
    let query = $query | str join " "
    let rows = $docs | each {|doc| [$doc.id $doc.title $doc.file] | str join "\t" } | str join "\n"
    if not (is-terminal --stdout) { return ($rows | ^fzf --exact --filter $query | complete | get stdout | str trim) }

    let picked = ($rows | ^fzf --exact --prompt "docs> " --query $query --delimiter "\t" --with-nth "1,2"
        --with-shell "sh -c" --preview "f={3}; head -n 200 \"${f%.pdf}.txt\"" --preview-window "down,60%" | complete)
    # esc, or nothing to pick
    if $picked.exit_code != 0 { return }
    browse ($picked.stdout | str trim | split row "\t" | last)
}

# Searches the text of every RFC, spec, NIST and own doc; a regular expression, case ignored unless it has capitals.
def "main grep" [...words: string] {
    if ($words | is-empty) { fail "usage: docs grep <words>" }
    let dirs = [rfc $OWN specs nist] | each { collection-dir $in } | where ($it | path exists)
    if ($dirs | is-empty) { fail "nothing here yet, run `docs sync`" }
    let search = [--smart-case --line-number --max-columns 200 --glob "*.txt" --regexp ($words | str join " ") -- ...$dirs]
    if not (is-terminal --stdout) { exec rg ...$search }
    ^rg --pretty ...$search | ^less --RAW-CONTROL-CHARS --quit-if-one-screen
}

# DevDocs in the browser, served to this machine alone until SERVE_HOURS are over.
def "main dev" [...query: string] {
    assert ($SERVE_PORT > 1024) $"dev: ($SERVE_PORT) needs root"
    assert ($SERVE_HOURS > 0) "dev: the server would stop at once"
    let dir = collection-dir devdocs
    let zims = index-read devdocs | each {|doc| $dir | path join $doc.file } | where ($it | path exists)
    if ($zims | is-empty) { fail "no DevDocs yet, run `docs sync devdocs`" }
    let base = $"http://127.0.0.1:($SERVE_PORT)/"
    if not (unit-active $"($SERVE_UNIT).service" --user) {
        (^systemd-run --user --quiet --collect $"--unit=($SERVE_UNIT)" $"--property=RuntimeMaxSec=($SERVE_HOURS)h"
            kiwix-serve --address 127.0.0.1 --port $SERVE_PORT ...$zims)
        # until it listens
        ^curl --silent --output /dev/null --retry 20 --retry-delay 1 --retry-connrefused $base
    }
    browse (if ($query | is-empty) { $base } else {
        $"($base)search?({pattern: ($query | str join ' '), 'books.filter.lang': eng} | url build-query)"
    })
}

# Files pdfs by hand, from a publisher no script may fetch from (ieee) or that wants a login; --title for a single one.
def "main add" [...pdfs: path, --title: string] {
    if ($pdfs | is-empty) or ($title != null and ($pdfs | length) > 1) {
        fail "usage: docs add <pdf>... | docs add <pdf> --title <title>"
    }
    let dir = collection-dir $OWN
    let pdfs = $pdfs | path expand
    for pdf in $pdfs { if not (is-pdf $pdf) { fail $"($pdf) is no pdf" } }
    dir-create $dir
    for pdf in $pdfs {
        let name = $pdf | path parse | get stem | str replace --all --regex '[^A-Za-z0-9.]+' "-" | str trim --char "-" | str trim --left --char "."
        let said = ^pdfinfo $pdf | complete | get stdout | parse --regex '(?m)^Title: +(?<title>\S.*)$' | get --optional 0.title
        let title = $title | default $said | default $name | str replace --all --regex '\s+' " "
        let file = $"($name).pdf"
        ^cp -- $pdf ($dir | path join $file)
        text-extract ($dir | path join $file)
        index-save $OWN (index-read $OWN | where name != $name | append {name: $name, title: $title, file: $file})
        print $"($OWN)/($name): ($title)"
    }
}

# Opens IEEE's free standards: accept the terms there, download what you want, then `docs add` the pdfs.
def "main ieee" [] { browse $IEEE }

# What is here: docs, size and last sync of each collection.
def "main list" [] {
    $COLLECTIONS | append $OWN | each {|name|
        let dir = collection-dir $name
        let here = $dir | path exists
        let count = if $name != rfc { index-read $name | length } else if $here {
            ls --short-names $dir | where name =~ '^rfc\d+[.]txt$' | length
        } else { 0 }
        let synced = try { open --raw ($dir | path join $MARK) | str trim | into datetime | format date "%F" } catch { "never" }
        let size = if $here { du $dir | get 0.physical } else { 0B }
        {collection: $name, docs: $count, size: $size, synced: (if $name == $OWN { "by hand" } else { $synced })}
    }
}

# Updates the collections named, all without a name; with --age-days only those that old.
def "main sync" [...names: string, --age-days: int] {
    assert ($age_days == null or $age_days > 0) $"sync: an age of ($age_days) days is always due"
    assert ($RFC | path exists) $"sync: no ($RFC) for the rfcs"
    let names = if ($names | is-empty) { $COLLECTIONS } else { $names }
    let unknown = $names | where $it not-in $COLLECTIONS
    if ($unknown | is-not-empty) { fail $"no collection ($unknown | str join ', '); there are ($COLLECTIONS | str join ', ')" }

    # one source down leaves the others their turn
    let failed = $names | each {|name|
        try {
            if $name == rfc { ^$RFC sync ...(if $age_days == null { [] } else { [--age-days $age_days] }) } else { collection-sync $name $age_days }
            null
        } catch {|err| print --stderr $err.msg; $name }
    } | compact
    if ($failed | is-not-empty) { fail $"not synced: ($failed | str join ', ')" }
}
