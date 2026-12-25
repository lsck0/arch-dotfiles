#!/usr/bin/env -S nu --no-config-file
# "<image>\t<thumb>\t<theme>\t<artist>\t<title>\t<palette>" per eligible wallpaper; <theme> and <palette> are empty unless `themes`
# lists them

const SELF = path self
use std/assert
use ($SELF | path expand | path dirname | path join ../../scripts/lib/shell.nu) [xdg-path]

const THUMB_SIZE = "800x800"
const THUMB_QUALITY = 88

def cache-dir []: nothing -> path { xdg-path cache quickshell image-picker }

def thumb-hash [image: string]: nothing -> string {
    assert ($image | str starts-with "/") $"thumb-hash: ($image) is not absolute, its hash would depend on the caller's dir"
    let stat = ls ($image | path expand) | first
    $"($image)\t($stat.size | into int):(($stat.modified | into int) // 1_000_000_000)" | hash md5
}

# File name to artist and work title from the credits table (`Artist: "Title" (year)`), since file names do not say
# where the artist ends; a row without a quoted title gives an empty one.
def artists-load [credits?: string]: nothing -> record {
    if $credits == null or not ($credits | path exists) { return {} }
    let artists = open --raw $credits | lines | parse --regex '^\| (?<file>[^| ]+) \| (?<artist>[^|:(]+)(?::\s*"(?<title>[^"]*)")?'
    | each { [$in.file {artist: ($in.artist | str trim), title: ($in.title? | default "")}] } | into record
    assert ($artists | columns | all { not ($in | str contains "/") }) $"artists-load: ($credits) names a path, rows look up file names"
    assert ($artists | values | all { $in.artist != "" }) $"artists-load: ($credits) credits nobody for a file"
    $artists
}

# The cached thumbnail, the image itself until thumbnails-spawn has made it.
def thumb-path [image: string]: nothing -> string {
    let thumb = cache-dir | path join $"((thumb-hash $image)).jpg"
    assert ($thumb != $image) $"thumb-path: ($image) is a thumbnail itself"
    if ($thumb | path exists) { $thumb } else { $image }
}

def row-render [image: string, theme: string, artists: record, palette: string = ""]: nothing -> string {
    assert (($theme == "") == ($palette == "")) $"row-render: theme '($theme)' and its palette come together"
    let credit = $artists | get --optional ($image | path basename) | default {artist: "", title: ""}
    assert ([$credit.artist $credit.title] | all { $in !~ '[\t\n]' }) $"row-render: the credit would split its row: ($credit | to nuon)"
    assert ($theme !~ '[\t\n]') $"row-render: the theme's name would split its row: ($theme | to nuon)"
    [$image (thumb-path $image) $theme $credit.artist $credit.title $palette] | str join "\t"
}

def thumbnails-spawn [images: list<string>]: nothing -> nothing {
    assert ($images | all { str starts-with "/" }) $"thumbnails-spawn: an image is not absolute: ($images | to nuon)"
    assert ((cache-dir | path type) == dir) $"thumbnails-spawn: no dir (cache-dir) for the lock"
    assert ($SELF | path exists) $"thumbnails-spawn: ($SELF) cannot call itself"
    if (which vipsthumbnail | is-not-empty) {
        let lock = cache-dir | path join lock
        ^setsid -f flock -n $lock $SELF thumbnails ...$images o+e> /dev/null
    }
}

def "main thumbnails" [...images: string] {
    assert ($THUMB_QUALITY in 1..100) $"thumbnails: jpeg quality ($THUMB_QUALITY)"
    assert ($THUMB_SIZE =~ '^\d+x\d+$') $"thumbnails: size ($THUMB_SIZE)"
    for image in ($images | where { path exists }) {
        let hash = thumb-hash $image
        let path = cache-dir | path join $"($hash).jpg"

        if not ($path | path exists) {
            try {
                # vipsthumbnail picks the saver from the last suffix
                let tmp = cache-dir | path join $"($hash).tmp.jpg"
                ^vipsthumbnail $image --size $THUMB_SIZE -o $"($tmp)[Q=($THUMB_QUALITY)]"
                mv --force $tmp $path
            }
        }
    }
}

def wallpaper-resolve [wallpaper_list: string, name: string]: nothing -> any {
    assert ($wallpaper_list | path exists) $"wallpaper-resolve: no ($wallpaper_list)"
    let found = do { ^$wallpaper_list --resolve $name } | complete
    if $found.exit_code != 0 { return null }

    let image = $found.stdout | str trim
    assert ($image | str starts-with "/") $"wallpaper-resolve: ($name) resolved to '($image)'"
    $image
}

def palette-json [theme: record]: nothing -> string {
    assert ($theme.colors | is-not-empty) "palette-json: a theme without colors"
    let palette = $theme | select special colors | to json --raw
    assert ($palette !~ '[\t\n]') $"palette-json: a tab or newline would split its row: ($palette)"
    $palette
}

def "main themes" [theme_dir: string, wallpaper_list: string, credits?: string] {
    mkdir (cache-dir)
    if ($theme_dir | path type) != dir { return }
    let rows = glob $"($theme_dir)/*.json" | sort
        | each {|file|
            let theme = open $file
            {theme: ($file | path parse | get stem), name: ($theme.wallpaper? | default ""), palette: (palette-json $theme)}
        }
        | where name != "" and not ($it.name | str contains /)
        | par-each {|t| $t | insert image (wallpaper-resolve $wallpaper_list $t.name) }
        | where image != null
        | sort-by theme
        | uniq-by image
    assert (($rows | get theme | uniq | length) == ($rows | length)) $"themes: a theme twice: ($rows | get theme | to nuon)"
    assert ($rows | all {|r| $r.palette != "" }) "themes: a theme without its palette"
    thumbnails-spawn $rows.image
    let artists = artists-load $credits

    $rows | each {|t| print (row-render $t.image $t.theme $artists $t.palette) } | ignore
}

# "<theme|wallpaper>\t<pick>\t<thumb>\t<palette>\t<title>" per recent pick in dot theme's record, themes first
def "main recent" [theme_dir: string, wallpaper_list: string, recent_file: string, credits?: string] {
    mkdir (cache-dir)
    let recent = try { open $recent_file | into record } catch { {} }
    let themes = $recent.themes? | default [] | each {|name|
        let theme = try { open ($theme_dir | path join $"($name).json") } catch { {} }
        let image = wallpaper-resolve $wallpaper_list ($theme.wallpaper? | default "")
        if $image != null { {kind: theme, pick: $name, image: $image, palette: (palette-json $theme)} }
    } | compact
    let wallpapers = $recent.wallpapers? | default [] | where { path exists }
        | each {|image| {kind: wallpaper, pick: $image, image: $image, palette: ""} }
    let rows = $themes ++ $wallpapers
    assert ($rows | all {|r| ($r.palette == "") == ($r.kind == wallpaper) }) "recent: only a theme carries a palette"
    assert ($rows | all {|r| $r.pick != "" }) "recent: a row that picks nothing"
    assert ($rows | skip while {|r| $r.kind == theme } | all {|r| $r.kind == wallpaper }) "recent: a theme after the wallpapers"
    thumbnails-spawn ($rows | each { $in.image })

    let artists = artists-load $credits
    $rows | each {|r|
        let title = if $r.kind == wallpaper { $artists | get --optional ($r.image | path basename) | get --optional title } else { "" }
        print ([$r.kind $r.pick (thumb-path $r.image) $r.palette $title] | str join "\t")
    } | ignore
}

def main [wallpaper_list: string, credits?: string] {
    assert ($wallpaper_list | path exists) $"image-picker: no ($wallpaper_list)"
    mkdir (cache-dir)
    # not qt's devicePixelRatio: it rounds a 1.67 scale to 2, so a 4k panel reads as 4608x2592
    let size = ^hyprctl -j monitors | from json | sort-by { $in.width * $in.height } | last | $"($in.width)x($in.height)"
    assert ($size =~ '^\d+x\d+$') $"image-picker: screen size ($size)"
    let images = ^$wallpaper_list --screen $size | lines | where { path exists }
    assert (($images | uniq | length) == ($images | length)) "image-picker: a wallpaper listed twice"
    thumbnails-spawn $images
    let artists = artists-load $credits

    $images | each { print (row-render $in "" $artists) } | ignore
}
