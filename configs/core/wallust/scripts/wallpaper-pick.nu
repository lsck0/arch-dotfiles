#!/usr/bin/env -S nu --no-config-file --stdin

use ../../../../scripts/lib/state.nu [xdg]
use std/assert

const THUMB_DIR = "wal/wallpaper-thumbs"
const THUMB_SIZE_PX = "480"
const RANDOM = "random"
const FZF_ERROR = 2

# Cached thumbnail keyed by mtime and size; chafa on the full image would decode megapixels per cursor move.
def thumb-of [file: path]: nothing -> path {
    let dir = xdg cache $THUMB_DIR
    let name = $file | path basename
    let stat = ls --long $file | first
    let mtime = $stat.modified | into int | $in // 1_000_000_000
    let thumb = $dir | path join $"($name).($mtime)-($stat.size | into int).jpg"
    assert ($THUMB_SIZE_PX =~ '^\d+$') $"thumb-of: vipsthumbnail knows no size ($THUMB_SIZE_PX)"
    assert (($thumb | path dirname) == $dir) $"thumb-of: ($thumb) lies outside ($dir), where old ones are removed"

    if not ($thumb | path exists) {
        mkdir $dir

        ls $dir | get name
        | where { ($in | path basename | str starts-with $"($name).") and ($in | str ends-with .jpg) }
        | each { rm --force $in } | ignore

        # a format vips cannot read previews from the full file below
        do { ^vipsthumbnail $file -s $THUMB_SIZE_PX -o $"($thumb)[Q=80]" } | complete | ignore
    }

    if ($thumb | path exists) { $thumb } else { $file }
}

# Read wallpaper paths on stdin, pick one in fzf with a thumbnail preview, print its path ("random" picks any).
def main []: string -> nothing {
    let wallpapers = $in | lines | where $it != ""
    if ($wallpapers | is-empty) { exit 1 }
    let self = $env.CURRENT_FILE | path expand
    assert ($RANDOM not-in ($wallpapers | path basename)) $"a wallpaper named ($RANDOM) could not be picked"
    assert ("'" not-in $self) $"the preview command cannot quote ($self)"

    let picked = try {
        $wallpapers | append $RANDOM | str join "\n"
        | (^fzf --prompt "wallpaper> " --delimiter / --with-nth=-1
            --preview-window "right:60%" --preview $"'($self)' preview {}")
        | str trim
    } catch {|e|
        # 1 no match, 130 esc: a cancel; 2 fzf itself failed, as without a terminal
        if $e.exit_code? != $FZF_ERROR { return }
        print --stderr "wallpaper: fzf failed, it needs a terminal"
        exit $FZF_ERROR
    }

    assert ($picked in $wallpapers or $picked == $RANDOM) $"fzf returned ($picked), which was not in the list"
    print (if $picked == $RANDOM { $wallpapers | shuffle | first } else { $picked })
}

# The fzf preview pane: a thumbnail of the wallpaper.
def "main preview" [wallpaper: string]: nothing -> nothing {
    if "FZF_PREVIEW_COLUMNS" not-in $env { error make {msg: "wallpaper-pick preview: only fzf runs it, it sets the pane's size"} }
    if $wallpaper == $RANDOM {
        print "(random)"
    } else {
        ^chafa $"--size=($env.FZF_PREVIEW_COLUMNS)x($env.FZF_PREVIEW_LINES)" (thumb-of $wallpaper)
    }
}
