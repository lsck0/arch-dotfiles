#!/usr/bin/env -S nu --no-config-file
# The places file keeps kio's ids and foreign bookmarks, and loses only the device backups dot no longer declares.

use std/assert
use mod.nu [places-xbel]

const BACKUPS = "file:///mnt/homelab/syncthing"
const FOREIGN = '<bookmark href="file:///srv/own"><title>Own</title></bookmark>'

def mark [href: string, title: string]: nothing -> record {
    {href: $href, title: $title, xml: $'<bookmark href="($href)"><title>($title)</title></bookmark>'}
}

def hrefs [text: string]: nothing -> list<string> {
    $text | parse --regex '<bookmark href="(?<href>[^"]+)"' | get href
}

def main [] {
    let dir = mktemp --directory --tmpdir dot-xdg-test-XXXXXX
    let file = $dir | path join user-places.xbel
    let marks = [(mark file:///home/a Home) (mark file:///home/a/music Music) (mark $"($BACKUPS)/pc" "PC backup")]

    let fresh = places-xbel $file $marks
    assert equal (hrefs $fresh) $marks.href "no file yet"
    assert ($fresh | str ends-with "</xbel>") $"no file yet: unclosed ($fresh)"

    let kio_mark = '<bookmark href="file:///home/a"><title>Heim</title><info><ID>17/0</ID></info></bookmark>'
    let held = $fresh | str replace $marks.0.xml $kio_mark | str replace "</xbel>" $"($FOREIGN)</xbel>"

    let cases = [
        [what live marks want];
        ["unchanged" $fresh $marks $marks.href]
        ["a foreign bookmark stays" $held $marks ($marks.href ++ [file:///srv/own])]
        ["a mark that is gone comes back" ($fresh | str replace $marks.1.xml "") $marks $marks.href]
        ["marks out of order" $fresh ($marks | reverse) ($marks.href | reverse)]
        ["a retired backup goes" $held ($marks | first 2) ($marks.href | first 2 | append file:///srv/own)]
    ]

    for c in $cases {
        $c.live | save --force $file
        let got = places-xbel $file $c.marks
        assert equal (hrefs $got) $c.want $c.what

        $got | save --force $file
        assert equal (places-xbel $file $c.marks) $got $"($c.what): a second pass changed it"
    }

    $held | save --force $file
    let renamed = places-xbel $file $marks
    rm --recursive --force $dir

    assert str contains $renamed "<title>Home</title><info><ID>17/0</ID></info>" "a renamed mark lost kio's id"
    assert str contains $renamed $FOREIGN "a foreign bookmark was rewritten"
}
