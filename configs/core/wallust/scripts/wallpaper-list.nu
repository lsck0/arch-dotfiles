#!/usr/bin/env -S nu --no-config-file

use ../../../../scripts/lib/state.nu [save-atomic xdg]
use ../../../../scripts/lib/usage.nu [die]
use std/assert

const PUBLIC_DIR = path self ../../../../wallpapers
const IMAGE_SUFFIXES = [jpg jpeg png gif webp]
const SCREEN_DEFAULT = "3840x2160"
const SCREEN_SHAPE = '^(?<width>\d+)x(?<height>\d+)$'
const CROP_PERCENT_MAX = 10
const UPSCALE_PERCENT_MAX = 105
const CACHE = "wallpaper-list/sizes.tsv"
# the bought ones, synced across machines by syncthing, absent on a machine without ~/sync
const BOUGHT = "sync/wallpapers"

# a user's own, kept apart from the repo's and the owner's: <pictures>/wallpapers, base/xdg's ~/pictures
const OWN = "wallpapers"
const PICTURES_DEFAULT = "pictures"

def bought-dir []: nothing -> path { $nu.home-dir | path join $BOUGHT }

def own-dir []: nothing -> path {
    let pictures = try { ^xdg-user-dir PICTURES | str trim } catch { "" }
    # xdg-user-dir answers $HOME itself when PICTURES is unset
    let pictures = if $pictures in ["" $nu.home-dir] { $nu.home-dir | path join $PICTURES_DEFAULT } else { $pictures }
    $pictures | path join $OWN
}

def images-in [dir: path]: nothing -> table {
    assert ($dir | str starts-with "/") $"images-in: ($dir) depends on the directory this runs in"
    assert ($IMAGE_SUFFIXES | all { $in == ($in | str lowercase) }) "images-in: a suffix with a capital matches no file"
    if not ($dir | path exists) { return [] }
    ls $dir | where type == file and ($it.name | path parse | get extension | str lowercase) in $IMAGE_SUFFIXES
    | each { {path: $in.name, mtime: ($in.modified | into int)} }
}

# By file name, ~/pictures/wallpapers shadows ~/sync/wallpapers, which shadows wallpapers/.
def wallpapers []: nothing -> table {
    let all = images-in $PUBLIC_DIR | append (images-in (bought-dir)) | append (images-in (own-dir))
        | insert name { $in.path | path basename } | reverse | uniq-by name
    assert ($all | is-not-empty) $"wallpapers: not even the repo's own in ($PUBLIC_DIR)"
    assert (($all.path | uniq --repeated) == []) "wallpapers: a file is listed twice"
    $all | reject name | sort-by path
}

# Header reads only, cached by mtime: one vipsheader call for every file the cache does not know.
def sizes-of [files: table]: nothing -> table {
    let cache_file = xdg cache $CACHE

    let cached = try {
        open --raw $cache_file | from tsv --noheaders | rename path mtime width height | into int mtime width height
    } catch { [] }

    let known = $files | each {|f| $cached | where path == $f.path and mtime == $f.mtime | get --optional 0 } | compact
    let unknown = $files | where path not-in $known.path

    let counted = ($known | length) + ($unknown | length)
    assert ($counted == ($files | length)) $"sizes-of: ($counted) of ($files | length) wallpapers are cached or new"
    let read = if ($unknown | is-empty) { [] } else {
        do { ^vipsheader ...$unknown.path } | complete | get stdout | lines
        | parse --regex '^(?<path>.*): (?<width>\d+)x(?<height>\d+) ' | into int width height | join $unknown path
    }

    let sizes = $known ++ $read | sort-by path | select path mtime width height
    assert (($sizes.path | uniq --repeated) == []) "sizes-of: a wallpaper has two sizes"
    assert (($sizes | length) <= ($files | length)) "sizes-of: a size for a wallpaper that is gone"

    $unknown | where path not-in $read.path
    | each { print --stderr $"wallpaper-list: skipping ($in.path): unreadable image" }

    if ($read | is-not-empty) or (($sizes | length) != ($cached | length)) {
        mkdir ($cache_file | path dirname)
        $sizes | to tsv --noheaders | save-atomic $cache_file
    }

    $sizes
}

# The file a bare wallpaper name refers to, the own one first, then the bought one; null when none.
export def wallpaper-resolve [name: string]: nothing -> any {
    if $name == "" or "/" in $name or $name in [. ..] { return null }
    let dirs = [(own-dir) (bought-dir) $PUBLIC_DIR]
    assert ($dirs | all { str starts-with "/" }) $"wallpaper-resolve: ($dirs | str join ', ') depend on the directory this runs in"
    $dirs | each { path join $name }
    | where { ($in | path type) == file }
    | get --optional 0
}

# Integers only: nu compares floats with a tolerance, which blurs the limits.
def fits-screen [width: int, height: int, screen: record]: nothing -> bool {
    assert ($width > 0) $"fits-screen: a picture ($width) wide"
    assert ($height > 0) $"fits-screen: a picture ($height) high"
    assert ($screen.width > 0 and $screen.height > 0) $"fits-screen: a screen of ($screen | to nuon)"
    assert ($CROP_PERCENT_MAX < 100) "fits-screen: a picture may be cropped to nothing"
    assert ($UPSCALE_PERCENT_MAX >= 100) "fits-screen: a picture of the screen's own size is refused"
    let sides = [($screen.width * $height) ($screen.height * $width)]
    let upscaled = 100 * $screen.width > $UPSCALE_PERCENT_MAX * $width or 100 * $screen.height > $UPSCALE_PERCENT_MAX * $height
    not $upscaled and (100 - $CROP_PERCENT_MAX) * ($sides | math max) <= 100 * ($sides | math min)
}

# List wallpapers a WxH screen shows without visible upscaling or cropping over a tenth, one path per line.
def main [--screen: string, --resolve: string]: nothing -> nothing {
    if $screen != null and $resolve != null { die --misuse "argument --resolve: not allowed with argument --screen" }

    assert ($SCREEN_DEFAULT =~ $SCREEN_SHAPE) $"the default screen ($SCREEN_DEFAULT) is not WxH"
    if $resolve != null {
        let path = wallpaper-resolve $resolve
        if $path == null { die $"no wallpaper named ($resolve)" }
        assert (($path | path basename) == $resolve) $"asked for ($resolve), found ($path)"
        print $path
        return
    }

    let parts = $screen | default $SCREEN_DEFAULT | str lowercase | parse --regex $SCREEN_SHAPE

    if ($parts | is-empty) or ($parts.0 | values | any { into int | $in == 0 }) {
        die --misuse $"argument --screen: not WxH: ($screen)"
    }

    let target = $parts.0 | update width { into int } | update height { into int }
    sizes-of (wallpapers) | where { fits-screen $in.width $in.height $target } | each { print $in.path } | ignore
}
