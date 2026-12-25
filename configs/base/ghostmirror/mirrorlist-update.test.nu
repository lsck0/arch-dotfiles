#!/usr/bin/env -S nu --no-config-file
# homelab-drop: which entries of a mirrorlist go, and that no public mirror ever does.

use std/assert
use scripts/mirrorlist-update.nu [homelab-drop]

const COMMENT = "# homelab mirror: lan-direct at home"
const LAB = "Server=https://lab.example/$repo/os/$arch"
const LAB_OLD = "Server=http://old.example/$repo/os/$arch"
const PUBLIC = ["# lastsync 20.12.2026" "## Germany" "Server=https://a.example/$repo/os/$arch" "" "Server=https://b.example/$repo/os/$arch"]

def main []: nothing -> nothing {
    let cases = [
        [what lines keep wants];
        ["the entry to keep stays whole" ([$COMMENT $LAB ""] ++ $PUBLIC) $LAB ([$COMMENT $LAB ""] ++ $PUBLIC)]
        ["an empty line drops every entry" ([$COMMENT $LAB ""] ++ $PUBLIC) "" $PUBLIC]
        ["a moved mirror's old entry goes with its blank" ([$COMMENT $LAB_OLD ""] ++ $PUBLIC) $LAB $PUBLIC]
        ["the old one goes, the kept one stays" ([$COMMENT $LAB_OLD "" $COMMENT $LAB ""] ++ $PUBLIC) $LAB ([$COMMENT $LAB ""] ++ $PUBLIC)]
        ["without a blank behind it the next mirror stays" ([$COMMENT $LAB_OLD] ++ $PUBLIC) "" $PUBLIC]
        ["an entry at the end" ($PUBLIC ++ [$COMMENT $LAB]) "" $PUBLIC]
        ["an entry between two mirrors" [($PUBLIC | last) $COMMENT $LAB "" ...$PUBLIC] "" [($PUBLIC | last) ...$PUBLIC]]
        ["no entry, nothing changes" $PUBLIC $LAB $PUBLIC]
        ["an empty list" [] "" []]
        ["a comment cut from its Server line" [$COMMENT "" ...$PUBLIC] "" $PUBLIC]
        ["a comment cut from both its lines" [$COMMENT ...$PUBLIC] $LAB $PUBLIC]
        ["a comment as the last line" ($PUBLIC ++ [$COMMENT]) "" $PUBLIC]
    ]
    assert equal ($cases.what | uniq) $cases.what "two cases share a name"

    let failed = $cases | each {|c|
        let got = homelab-drop $c.lines $c.keep
        let again = homelab-drop $got $c.keep
        [
            (if $got != $c.wants { $"($c.what): got ($got | to nuon), wants ($c.wants | to nuon)" })
            (if $again != $got { $"($c.what): a second pass changes ($got | to nuon) to ($again | to nuon)" })
        ]
    } | flatten | compact

    assert ($failed | is-empty) ($failed | str join "\n")
}
