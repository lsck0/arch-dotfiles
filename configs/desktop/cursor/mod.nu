# rose-pine's cursor recoloured to the palette as one hyprcursor and xcursor theme; stock rose-pine before a build.

use module.nu *
use std/assert
use ../../core/wallust/scripts/palette.nu [ACCENT_RATIO FOREGROUND_RATIO hex-to-rgb readable-on rgb-to-hex]
use ../hyprland/mod.nu [hyprland-live reload]
export use scripts/size.nu [CURSOR_SIZE_PX cursor-size]

export const meta = {
    packages: {pacman: [hyprcursor librsvg rose-pine-cursor rose-pine-hyprcursor xorg-xcursorgen]}
}

export const options = {
    active: {
        type: bool
        default: true
        doc: "Hyprland, X11, gtk and KDE apps take the palette's cursor; off, they keep the stock rose-pine one"
        label: "Palette cursor"
        scope: user
    }
    size_px: {
        type: int
        default: $CURSOR_SIZE_PX
        doc: "Pointer size in Hyprland, X11, gtk and KDE apps; scaled outputs ask for up to twice it"
        label: "Cursor size"
        min: 16
        max: 128
        scope: user
        apply: relogin
    }
}

const CURSOR_THEME = "palette-cursor"
# fallback theme: source of every xcursor name and of the animated wait cursors the hyprcursor set lacks
export const STOCK = "BreezeX-RosePine-Linux"

const SELF = path self
const SOURCE_PACKAGE = "rose-pine-hyprcursor"
const SOURCE_DIR = "/usr/share/icons/rose-pine-hyprcursor/hyprcursors"
const STOCK_CURSORS = "/usr/share/icons/BreezeX-RosePine-Linux/cursors"
# 1x, 1.6x and 2x of the size: what scaled outputs and GDK_SCALE ask an X11 app for
const XCURSOR_FACTORS = [1.0 1.6 2.0]
# rose-pine's colours, by the palette role each takes; a badge draws its glyph in the outline colour
const SOURCE_COLORS = {
    body: ["191724"]
    outline: ["e0def4" "f2e9e1"]
    c1: ["eb6f92" "b4637a" "ed1515" "ff0045"]
    c2: ["31748f" "18c087" "11d116"]
    c3: ["f6c177" "ea9d34" "f67400" "f7a61f" "ef6501"]
    c4: ["9ccfd8" "3daee9" "18a0fb" "2eafbb" "2c2f78"]
    c5: ["c4a7e7"]
    c6: ["ebbcba" "d7827e"]
}
const ACCENT_SLOTS = [c1 c2 c3 c4 c5 c6]

def theme-dir []: nothing -> path { xdg data icons $CURSOR_THEME }

def cache-dir []: nothing -> path { xdg cache dotfiles cursor }

# Body on background, outline readable on it, accents readable under the badge glyph; rose-pine's before a palette.
def cursor-colors []: nothing -> record {
    let hexes = $SOURCE_COLORS | values | flatten
    assert equal ($hexes | uniq --repeated) [] "cursor-colors: one source colour in two roles"
    assert equal ($SOURCE_COLORS | columns | skip 2) $ACCENT_SLOTS "cursor-colors: ACCENT_SLOTS are not the roles after body and outline"
    let p = palette-load
    if $p == null { return ($SOURCE_COLORS | update cells { $"#($in.0)" }) }

    let body = $p.bg | hex-to-rgb
    let outline = $p.fg | hex-to-rgb | readable-on $body --ratio $FOREGROUND_RATIO

    $ACCENT_SLOTS | reduce --fold {body: ($body | rgb-to-hex --prefix "#"), outline: ($outline | rgb-to-hex --prefix "#")} {|slot, acc|
        $acc | insert $slot ($p | get $slot | hex-to-rgb | readable-on $outline --ratio $ACCENT_RATIO | rgb-to-hex --prefix "#")
    }
}

def svg-recolor [colors: record]: string -> string {
    let svg = $in
    assert equal ($colors | columns) ($SOURCE_COLORS | columns) "svg-recolor: a role without its colour"
    assert ($colors | values | all { $in =~ '^#[0-9a-fA-F]{6}$' }) $"svg-recolor: not #rrggbb: ($colors | to nuon)"
    $SOURCE_COLORS | items {|role, hexes| {role: $role, hexes: $hexes} } | reduce --fold $svg {|r, acc|
        $acc | str replace --all --regex $"\(?i\)#\(($r.hexes | str join '|')\)\\b" ($colors | get $r.role)
    }
}

# The source package's shapes unpacked once per version: <cache>/source/<version>/<shape>/{meta.hl,*.svg}.
def source-extract []: nothing -> path {
    let source = cache-dir | path join source
    let version = package-version $SOURCE_PACKAGE
    if $version == null { error make {msg: $"cursor: ($SOURCE_PACKAGE) is not installed"} }
    let dir = $source | path join $version

    if ($dir | path exists) { return $dir }
    let next = cache-dir | path join stage-extract
    rm --recursive --force $next

    let shapes = glob ($SOURCE_DIR | path join "*.hlc")
    if ($shapes | is-empty) { error make {msg: $"cursor: no shapes in ($SOURCE_DIR)"} }

    for hlc in $shapes {
        let shape = $next | path join ($hlc | path parse | get stem)
        dir-create $shape
        ^bsdtar -xf $hlc -C $shape
    }

    assert equal (ls $next | length) ($shapes | length) "cursor: two shapes unpacked into one dir"
    rm --recursive --force $source
    dir-create $source
    mv $next $dir

    $dir
}

def meta-read [file: path]: nothing -> record {
    let rows = open --raw $file | lines | parse --regex '^\s*(?<key>\w+)\s*=\s*(?<value>.*?)\s*$'
    let get = {|key| $rows | where key == $key | get value | first }

    let meta = {
        hotspot_x: (do $get hotspot_x | into float)
        hotspot_y: (do $get hotspot_y | into float)
        image: (do $get define_size | split row "," | last | str trim)
    }

    # fractions of the image: in pixels every click would land in the far corner
    if ([$meta.hotspot_x $meta.hotspot_y] | any {|f| $f < 0.0 or $f > 1.0 }) { error make {msg: $"cursor: ($file) has a hotspot outside its image"} }
    $meta
}

# Every stock xcursor name that is or links to one of the shapes, by that shape.
def stock-names [shapes: list<string>]: nothing -> table<name: string, shape: string> {
    ls --long $STOCK_CURSORS | each {|e|
        let name = $e.name | path basename
        {name: $name, shape: (if $e.type == symlink { $e.target | path basename } else { $name })}
    } | where shape in $shapes
}

# hyprcursor-util's working state, recoloured: <src>/manifest.hl, <src>/hyprcursors/<shape>/{meta.hl,*.svg}.
def shapes-recolor [shapes: path, colors: record, src: path]: nothing -> nothing {
    assert ($shapes != ($src | path join hyprcursors)) "cursor: the recolouring would overwrite the unpacked source"
    for shape in (ls $shapes | get name) {
        let dest = $src | path join hyprcursors ($shape | path basename)
        dir-create $dest
        ^cp ($shape | path join meta.hl) $dest

        for svg in (glob ($shape | path join "*.svg")) {
            open --raw $svg | svg-recolor $colors | save ($dest | path join ($svg | path basename))
        }
    }

    assert equal (ls ($src | path join hyprcursors) | length) (ls $shapes | length) "cursor: a shape was left out"
    let manifest = [
        $"name = ($CURSOR_THEME)" "description = rose-pine's cursors in the palette's colours" "version = 1"
        "cursors_directory = hyprcursors"
    ]
    assert ($manifest.0 | str ends-with $CURSOR_THEME) "cursor: hyprcursor-util names its output dir after another theme"
    $manifest | to text | save ($src | path join manifest.hl)
}

def hyprcursor-build [src: path, out: path]: nothing -> nothing {
    let built = cache-dir | path join stage-hyprcursor
    dir-create $built
    ^hyprcursor-util --create $src -o $built out> /dev/null
    assert equal ($out | path type) dir $"cursor: cp would write the theme over ($out)"
    let theme = glob ($built | path join $"theme_($CURSOR_THEME)" "*")
    if ($theme | is-empty) { error make {msg: $"cursor: hyprcursor-util built nothing from ($src)"} }
    ^cp --recursive ...$theme $out
}

# One xcursor per shape at XCURSOR_FACTORS of size with the hyprcursor hotspots, and a link for every stock name of it.
def xcursor-build [shapes: path, out: path, size: int]: nothing -> nothing {
    assert ($size > 0) $"cursor: xcursors of ($size) px"
    assert equal $XCURSOR_FACTORS.0 1.0 "cursor: no xcursor at the size an unscaled app asks for"
    assert equal ($XCURSOR_FACTORS | sort | uniq) $XCURSOR_FACTORS "cursor: xcursorgen takes each size once, in order"
    let cursors = $out | path join cursors
    let pngs = cache-dir | path join stage-xcursor
    dir-create $cursors $pngs
    let names = ls $shapes | get name | path basename
    assert ($names | is-not-empty) $"cursor: no shapes in ($shapes)"

    assert equal ($names | uniq --repeated) [] "cursor: two shapes would build one xcursor"
    $names | par-each {|shape|
        let meta = meta-read ($shapes | path join $shape meta.hl)
        let svg = $shapes | path join $shape $meta.image
        let config = $XCURSOR_FACTORS | each { $in * $size | math round | into int } | each {|size|
            let png = $pngs | path join $"($shape)-($size).png"
            ^rsvg-convert --width $size --height $size $svg --output $png
            let hot = {|f| [($f * $size | math round | into int) ($size - 1)] | math min }
            $"($size) (do $hot $meta.hotspot_x) (do $hot $meta.hotspot_y) ($png)"
        }
        let file = $pngs | path join $"($shape).cfg"
        $config | to text | save $file
        ^xcursorgen $file ($cursors | path join $shape)
    } | ignore

    stock-names $names | where name != $it.shape | each {|a| ^ln -s $a.shape ($cursors | path join $a.name) } | ignore
    ["[Icon Theme]" $"Name=($CURSOR_THEME)" $"Inherits=($STOCK)"] | to text | save ($out | path join index.theme)
}

# Builds the theme beside the live one and swaps it in, then hands it to a running Hyprland and the session environment.
export def build [colors_json: string, size: string]: nothing -> nothing {
    let dest = theme-dir
    # dest is removed below
    assert equal ($dest | path split | last 2) [icons $CURSOR_THEME] $"cursor: ($dest) is no theme of this module"
    assert (($size | into int) > 0) $"cursor: a theme of ($size) px"
    let shapes = source-extract
    let src = cache-dir | path join stage-source
    let next = cache-dir | path join stage-theme
    let stages = [$src $next (cache-dir | path join stage-hyprcursor) (cache-dir | path join stage-xcursor)]

    assert ($shapes not-in $stages) "cursor: the unpacked source would go with the stages"
    rm --recursive --force ...$stages
    dir-create $src $next

    shapes-recolor $shapes ($colors_json | from json) $src
    hyprcursor-build $src $next
    xcursor-build ($src | path join hyprcursors) $next ($size | into int)

    # hyprland's drop-in looks for the one, X11 apps read the others; the live theme goes only for a whole one
    assert ($next | path join manifest.hl | path exists) "cursor: a theme hyprland cannot load"
    assert ($next | path join index.theme | path exists) "cursor: a theme X11 apps cannot load"
    assert (ls ($next | path join cursors) | is-not-empty) "cursor: a theme without xcursors"
    dir-create ($dest | path dirname)
    rm --recursive --force $dest
    mv $next $dest
    rm --recursive --force ...$stages

    if (hyprland-live) {
        # dynamic-cursors caches the theme by name and size (highres.cpp): its hyprcursor off drops the stale copy
        ^hyprctl eval "hl.config({ plugin = { dynamic_cursors = { hyprcursor = { enabled = false } } } })" | ignore
        ^hyprctl setcursor $CURSOR_THEME $size out> /dev/null
        ^systemctl --user set-environment $"XCURSOR_THEME=($CURSOR_THEME)" $"HYPRCURSOR_THEME=($CURSOR_THEME)"
        reload
    }
}

# The xcursor theme the session's apps are pointed at.
export def cursor-name [active: bool]: nothing -> string {
    assert ($CURSOR_THEME != $STOCK) "cursor-name: the option would switch nothing"
    if $active { $CURSOR_THEME } else { $STOCK }
}

# hyprland's environment, from a drop-in that only names a built theme
def hyprland-dropin []: nothing -> string {
    let manifest = theme-dir | path join manifest.hl
    # both variables name a theme by its dir
    assert equal ($manifest | path dirname | path basename) $CURSOR_THEME "cursor: the drop-in checks another theme"
    assert ($manifest | str starts-with "/") $"cursor: hyprland resolves ($manifest) against its own dir"

    [
        $"local built = io.open\(($manifest | to json)\)"
        "if built then"
        "    built:close()"
        $"    hl.env\(\"HYPRCURSOR_THEME\", ($CURSOR_THEME | to json)\)"
        $"    hl.env\(\"XCURSOR_THEME\", ($CURSOR_THEME | to json)\)"
        "end"
    ] | to text
}

export def hypr-reload []: nothing -> nothing { reload }

export def link [cfg: record] {
    if not $cfg.active { return [] }
    # index.theme lists the parents by comma
    assert ([$CURSOR_THEME $STOCK] | all { $in !~ '[,\s]' }) "cursor: a theme name that splits the Inherits list"

    [
        (file-text (xdg config hypr dropins cursor.lua) (hyprland-dropin) --then (then-step hypr-reload))
        # X11 apps started without XCURSOR_THEME take the default theme
        (file-text (xdg data icons default index.theme) $"[Icon Theme]\nInherits=($CURSOR_THEME),($STOCK)\n")
    ]
}

export def theme [cfg: record, wallpaper: string] {
    # off, gtk, plasma and hyprland all name the stock theme: nothing would read a build, its undo removes the old one
    if not $cfg.active { return [] }

    assert ($SOURCE_PACKAGE in $meta.packages.pacman) $"cursor: the build reads ($SOURCE_PACKAGE), which nothing installs"
    assert ($STOCK_CURSORS | str contains $"/($STOCK)/") "cursor: names of one stock theme, fallback to another"
    assert ($CURSOR_SIZE_PX >= $options.size_px.min) "cursor: the default size is under the option's minimum"
    assert ($CURSOR_SIZE_PX <= $options.size_px.max) "cursor: the default size is over the option's maximum"
    let colors = cursor-colors
    let size = $cfg.size_px | into string
    let key = [(package-version $SOURCE_PACKAGE) ($colors | to nuon) (open --raw $SELF | hash sha256) $size] | str join " "

    step build ($colors | to json --raw) $size --key $key --undo [rm --recursive --force (theme-dir)]
}
