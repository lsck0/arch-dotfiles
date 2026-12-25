#!/usr/bin/env -S nu --no-config-file
# preferences.xml: a group is set where inkscape reads it, everything else in the file stays.

use std/assert
use checks.nu [check checks-exit]
use mod.nu [preferences-set]

const DESK = {deskcolor: "#1a1b26"}

# The attributes of each group with this id under parent, in the file's order.
def groups [file: path, parent: string, id: string]: nothing -> list<record> {
    let tree = open --raw $file | from xml
    assert equal $tree.tag inkscape $"($file) lost its root"
    let parents = $tree.content | where { $in.tag == group and $in.attributes.id? == $parent }
    assert ($parents | is-not-empty) $"($file) has no group ($parent)"
    $parents.content | flatten | where { $in.attributes.id? == $id } | get attributes
}

def main []: nothing -> nothing {
    let root = mktemp --directory --tmpdir dot-inkscape-test-XXXXXX
    let rows = try {
        let fresh = $root | path join new preferences.xml
        preferences-set $fresh template/base ($DESK | to nuon)

        # template twice: inkscape reads the first group of an id
        let used = $root | path join preferences.xml
        ('<?xml version="1.0"?><inkscape version="1"><group id="options"><group id="boot" enabled="1" keep="yes"/></group>'
            + '<group id="template"><group id="base" pagecolor="#fff"/></group>'
            + '<group id="template"><group id="base" deskcolor="#second"/></group></inkscape>') | save $used
        preferences-set $used template/base ($DESK | to nuon)
        preferences-set $used options/boot '{enabled: "0"}'
        let once = open --raw $used
        preferences-set $used options/boot '{enabled: "0"}'

        let foreign = $root | path join foreign preferences.xml
        mkdir ($foreign | path dirname)
        "<svg/>" | save $foreign
        let refused = try { preferences-set $foreign template/base ($DESK | to nuon); false } catch { true }
        assert equal (open --raw $foreign) "<svg/>" "a file that is not inkscape's was replaced"

        let first_only = [({id: base, pagecolor: "#fff"} | merge $DESK) {id: base, deskcolor: "#second"}]

        [
            (check "a new file" [({id: base} | merge $DESK)] (groups $fresh template base))
            (check "only the first group of an id" $first_only (groups $used template base))
            (check "an attribute beside the set one stays" [{id: boot, enabled: "0", keep: yes}] (groups $used options boot))
            (check "a second run changes nothing" $once (open --raw $used))
            (check "another program's file is refused" true $refused)
        ]
    } catch {|e| rm --recursive --force $root; error make $e }
    rm --recursive --force $root
    assert not ($root | path exists) $"($root) is left behind"
    checks-exit inkscape.test $rows
}
