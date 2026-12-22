use module.nu *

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
    if ($file | path exists) { open --raw $file | from xml } else { {tag: inkscape, attributes: {version: "1"}, content: []} }
}

# The first group of each id along ids, created where missing, with attributes merged into the last.
def group-merge [ids: list<string>, attributes: record]: record -> record {
    let node = $in
    if ($ids | is-empty) { return ($node | update attributes { merge $attributes }) }

    let index = $node.content | enumerate | where {|c| $c.item.tag == group and $c.item.attributes.id? == $ids.0 } | get --optional 0.index
    let child = if $index == null { {tag: group, attributes: {id: $ids.0}, content: []} } else { $node.content | get $index }
    let merged = $child | group-merge ($ids | skip 1) $attributes
    $node | update content { if $index == null { append $merged } else { update $index $merged } }
}

def preferences-has [file: path, path: string, attributes: record]: nothing -> bool {
    let tree = preferences-read $file
    ($tree | group-merge ($path | split row /) $attributes) == $tree
}

def preferences-step [file: path, path: string, attributes: record]: nothing -> record {
    step preferences-set $file $path ($attributes | to nuon) --done=(preferences-has $file $path $attributes)
}

export def preferences-set [file: path, path: string, attributes: string]: nothing -> nothing {
    let tree = preferences-read $file | group-merge ($path | split row /) ($attributes | from nuon)
    mkdir ($file | path dirname)
    $"($PREFERENCES_DECLARATION)\n($tree | to xml --indent 2)\n" | save --force $file
}

export def link [cfg: record] {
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
    if not (command-exists inkscape) or $p == null { return [] }
    [(preferences-step (xdg config inkscape preferences.xml) $DESK {deskcolor: $p.bg_conditioned})]
}
