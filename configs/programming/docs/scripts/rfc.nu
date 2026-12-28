#!/usr/bin/env -S nu --no-config-file
# Every RFC as text, offline: `rfc 9110` opens one, `rfc tls 1.3` searches the index, `rfc sync` updates the mirror.

const REPO = path self | path expand | path dirname --num-levels 5
use std/assert
use ($REPO | path join scripts lib state.nu) [xdg dir-create save-atomic]

const SOURCE = "rsync.rfc-editor.org::rfcs-text-only/"
const INDEX = "rfc-index.txt"
# marks a dir as the mirror, which --delete may empty, and holds the time of the last whole sync
const MARK = ".mirror"
const IDLE_TIMEOUT_S = 60

def mirror-dir []: nothing -> path {
    let dir = xdg data rfc
    assert ($dir | str ends-with "/rfc") $"mirror-dir: ($dir) is not the mirror's own, a sync deletes what it does not know"
    $dir
}

# The time of the last whole sync, null before the first.
def synced-at [dir: path]: nothing -> any {
    assert ($MARK !~ '/') $"synced-at: ($MARK) lies outside the mirror"
    try { open --raw ($dir | path join $MARK) | str trim | into datetime } catch { null }
}

# The index's entries, one line each: the number, then title, authors, date and what obsoletes it.
export def index-parse []: string -> table<number: int, text: string> {
    let entries = $in | split row --regex '\n\s*\n' | each { str replace --all --regex '\s+' " " | str trim }
        | parse --regex '^(?<number>\d+) (?<text>.+)$'
        | update number { into int }
        | update text { str replace --regex ' \(Format: [^)]*\)' "" | str replace --regex ' \(DOI: [^)]*\)' "" }
    assert ($entries | all { $in.number > 0 }) "index-parse: an entry without its number"
    assert ($entries | all { $in.text !~ '[\t\n]' }) "index-parse: an entry of two rows or columns in the search"
    $entries
}

def rfc-open [dir: path, number: int]: nothing -> nothing {
    assert ($number > 0) $"rfc-open: ($number) numbers no RFC"
    let file = $dir | path join $"rfc($number).txt"
    if not ($file | path exists) { error make --unspanned {msg: $"rfc: no RFC ($number) in ($dir)"} }
    exec less -- $file
}

def main [...query: string] {
    let dir = mirror-dir
    let index = $dir | path join $INDEX
    if not ($index | path exists) { error make --unspanned {msg: "rfc: no local mirror yet, run `rfc sync`"} }

    let query = $query | str join " "
    let number = $query | parse --regex '^(?i:rfc)?\s*0*(?<number>[1-9]\d*)$' | get --optional 0.number
    if $number != null { return (rfc-open $dir ($number | into int)) }

    let rows = open --raw $index | index-parse | each {|entry| $"($entry.number)\t($entry.text)" } | str join "\n"
    # without a terminal, an agent's or a pipe: the matches themselves
    if not (is-terminal --stdout) { return ($rows | ^fzf --exact --filter $query | complete | get stdout | str trim) }

    let picked = $rows | ^fzf --exact --prompt "rfc> " --query $query --preview $"cat ($dir)/rfc{1}.txt" --preview-window "down,60%" | complete
    # esc, or nothing to pick
    if $picked.exit_code != 0 { return }
    rfc-open $dir ($picked.stdout | split row "\t" | first | into int)
}

# Mirrors the RFC Editor's text files; with --age-days only once the last sync is that old.
def "main sync" [--age-days: int] {
    assert ($SOURCE | str ends-with "/") $"sync: ($SOURCE) without its slash lands in a dir of its own"
    assert ($age_days == null or $age_days > 0) $"sync: an age of ($age_days) days is always due"
    let dir = mirror-dir
    let last = synced-at $dir
    if $age_days != null and $last != null and (date now) - $last < ($age_days * 1day) { return }

    dir-create $dir
    let mark = $dir | path join $MARK
    if not ($mark | path exists) {
        if (ls --all $dir | is-not-empty) { error make --unspanned {msg: $"rfc: ($dir) holds other files, which a sync would delete"} }
        "" | save-atomic $mark
    }
    assert ($mark | path exists) "sync: the next one would refuse its own mirror"

    let progress = if (is-terminal --stdout) { [--info=progress2] } else { [] }
    # --safe-links: nothing the server sends may point out of the mirror
    (^rsync --recursive --links --safe-links --times --compress --delete --chmod=D755,F644 $"--exclude=/($MARK)"
        $"--timeout=($IDLE_TIMEOUT_S)" ...$progress $SOURCE $"($dir)/")
    if not ($dir | path join $INDEX | path exists) { error make --unspanned {msg: $"rfc: ($SOURCE) sent no ($INDEX)"} }

    date now | format date "%+" | save-atomic $mark
}
