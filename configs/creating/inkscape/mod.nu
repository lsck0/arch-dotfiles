use module.nu *
use std/assert

export const meta = {packages: {pacman: [fig2dev inkscape optipng uv]}}

export const options = {mcp: $MCP_OPTION}

# MCP_FROZEN cuts off its deps (mcp-uvx); bump both together
const MCP_VERSION = "2.0.0"
const MCP_FROZEN = "2026-11-09"
# inkex pins lxml 5.4.0, which has no wheel for and fails to build on python 3.14
const MCP_PYTHON = "3.12"
# inkscape merges its preferences over the built-in ones by group id, reading the first group of an id, so a file
# holding only the groups set here is complete
const PREFERENCES_DECLARATION = '<?xml version="1.0" encoding="UTF-8" standalone="no"?>'
const START_SCREEN = {path: options/boot, attributes: {enabled: "0"}}
# a new document's canvas desk; the built-in light grey glares around the page on a dark theme
const DESK = "template/base"

def preferences-read [file: path]: nothing -> record {
    if not ($file | path exists) { return {tag: inkscape, attributes: {version: "1"}, content: []} }
    let tree = open --raw $file | from xml
    # merged into anything else, the write would replace a file that is not inkscape's
    if $tree.tag != inkscape { error make {msg: $"inkscape: ($file) holds <($tree.tag)>, not preferences"} }
    $tree
}

# The first group of each id along ids, created where missing, with attributes merged into the last.
def group-merge [ids: list<string>, attributes: record]: record -> record {
    let node = $in
    assert ("" not-in $ids) "inkscape: a group without an id is never found again"
    if ($ids | is-empty) { return ($node | update attributes { merge $attributes }) }

    let index = $node.content | enumerate | where {|c| $c.item.tag == group and $c.item.attributes.id? == $ids.0 } | get --optional 0.index
    let child = if $index == null { {tag: group, attributes: {id: $ids.0}, content: []} } else { $node.content | get $index }
    let merged = $child | group-merge ($ids | skip 1) $attributes
    let content = if $index == null { $node.content | append $merged } else { $node.content | update $index $merged }
    let added = ($content | length) - ($node.content | length)
    assert ($merged.attributes.id == $ids.0) $"inkscape: group ($ids.0) became ($merged.attributes.id)"
    assert ($added == (if $index == null { 1 } else { 0 })) $"inkscape: merging ($ids.0) added ($added) groups beside it"
    $node | update content $content
}

def preferences-has [file: path, path: string, attributes: record]: nothing -> bool {
    assert ($attributes | is-not-empty) $"inkscape: nothing to set at ($path), every file would pass"
    let tree = preferences-read $file
    ($tree | group-merge ($path | split row /) $attributes) == $tree
}

def preferences-step [file: path, path: string, attributes: record]: nothing -> record {
    assert not ($path =~ '^/|/$|//') $"inkscape: ($path) has a group without a name"
    assert ($attributes | values | all { ($in | describe) == string }) $"inkscape: an attribute at ($path) is no text, xml has nothing else"
    step preferences-set $file $path ($attributes | to nuon) --done=(preferences-has $file $path $attributes)
}

export def preferences-set [file: path, path: string, attributes: string]: nothing -> nothing {
    let wanted = $attributes | from nuon
    if ($wanted | describe) !~ '^record' { error make {msg: $"inkscape: ($attributes) names no attributes"} }
    assert ($file | str ends-with preferences.xml) $"inkscape: ($file) is not the file it reads"
    let tree = preferences-read $file | group-merge ($path | split row /) $wanted
    mkdir ($file | path dirname)
    $"($PREFERENCES_DECLARATION)\n($tree | to xml --indent 2)\n" | save --force $file
    assert (preferences-has $file $path $wanted) $"inkscape: ($path) in ($file) does not hold ($attributes)"
}

export def link [cfg: record] {
    assert (($MCP_FROZEN | into datetime) < (date now)) $"inkscape: deps cut off at ($MCP_FROZEN) are not cut off yet"
    assert ($START_SCREEN.path != $DESK) "inkscape: the start screen and the desk are one group, the theme would undo the link"
    assert (($MCP_PYTHON | split row "." | get 1 | into int) < 14) $"inkscape: lxml does not build on python ($MCP_PYTHON)"
    if not (command-exists inkscape) { return [] }

    [
        (preferences-step (xdg config inkscape preferences.xml) $START_SCREEN.path $START_SCREEN.attributes)
        (if $cfg.mcp {
            (mcp-uvx inkscape-mcp $"inkscape-mcp==($MCP_VERSION)" $MCP_FROZEN [inkscape-mcp --mode stdio] inkscape_mcp
                --python $MCP_PYTHON --env-vars {FASTMCP_CHECK_FOR_UPDATES: "off"})
        })
    ]
}

# Read when inkscape starts: an open document keeps its desk, a new one takes the palette's.
export def theme [cfg: record, wallpaper: string] {
    let p = palette-load
    assert ($p == null or $p.bg_conditioned =~ '^#[0-9A-Fa-f]{6}$') $"inkscape: ($p.bg_conditioned?) is no colour for the desk"
    if not (command-exists inkscape) or $p == null { return [] }
    [(preferences-step (xdg config inkscape preferences.xml) $DESK {deskcolor: $p.bg_conditioned})]
}
