#!/usr/bin/env -S nu --no-config-file --stdin

use ../../../../scripts/lib/state.nu [xdg]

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

    let picked = try {
        $wallpapers | append $RANDOM | str join "\n"
        | (^fzf --prompt "wallpaper> " --delimiter / --with-nth=-1
            --preview-window "right:60%" --preview $"'($self)' preview {}")
        | str trim
    } catch {|e|
        # 1 no match, 130 esc: a cancel; 2 fzf itself failed, as without a terminal
        if $e.exit_code? != $FZF_ERROR { return }
        print -e "wallpaper: fzf failed, it needs a terminal"
        exit $FZF_ERROR
    }

    print (if $picked == $RANDOM { $wallpapers | shuffle | first } else { $picked })
}

# The fzf preview pane: a thumbnail of the wallpaper.
def "main preview" [wallpaper: string]: nothing -> nothing {
    if $wallpaper == $RANDOM {
        print "(random)"
    } else {
        ^chafa $"--size=($env.FZF_PREVIEW_COLUMNS)x($env.FZF_PREVIEW_LINES)" (thumb-of $wallpaper)
    }
}
