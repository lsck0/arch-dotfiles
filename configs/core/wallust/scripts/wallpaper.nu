use std/assert
use font.nu [font-save]
use palette.nu [condition-derived hex-to-rgb]
use wallpaper-list.nu [wallpaper-resolve]
use ../../../../scripts/lib/proc.nu [notify]
use ../../../../scripts/lib/state.nu [file-trim save-atomic tmp-dir-run xdg]
use ../../../../scripts/toggles/lib.nu [shell-call]

const INTERNAL = path self ../../../../scripts/lib/internal.nu
const LIST = path self wallpaper-list.nu
const PICK = path self wallpaper-pick.nu
const THEMES = path self ../../../../themes
const COLORS_TEMPLATE = path self ../config/templates/wal/colors.json
const WAL = "wal"
# a theme's name, or DERIVED for the wallpaper's palette; named for nvim, its first reader
const RECORD = "nvim_theme"
const DERIVED = "pywal"
# wallpaper, palette (a RECORD value), nonce; renamed to TAKEN before applying, so a newer request is a new file
const REQUEST = "theme.request"
const TAKEN = "theme.taken"
const UNIT = "dot-theme.service"
# the last picks, newest first: RECENT_KEPT themes by name and as many wallpapers by path
const RECENT = "theme-recent.json"
const RECENT_KEPT = 4
# requests a switch waits through before it gives up on being the last
const REQUEST_ROUNDS_MAX = 100

def wal [...parts: string]: nothing -> path {
    assert not ($parts | any { str starts-with "/" }) $"wal: ($parts | str join ' ') leaves the cache dir"
    xdg cache $WAL ...$parts
}

def recorded []: nothing -> string {
    let palette = file-trim (wal $RECORD)
    assert ("\n" not-in $palette) $"recorded: ($RECORD) holds more than the palette's name: ($palette)"
    $palette
}

def request-file []: nothing -> path { xdg runtime $REQUEST }

def request-pending []: nothing -> bool { request-file | path exists }

# The newest request, moved aside so the path unit only sees what arrives after it; "" when none waits.
def request-take []: nothing -> string {
    let taken = xdg runtime $TAKEN
    # the path unit starts the service while the request is there
    assert ($taken != (request-file)) "request-take: a taken request would start the next run"
    assert (($taken | path dirname) == (request-file | path dirname)) "request-take: moved across dirs, a request could be read half written"
    if (do { ^mv -f (request-file) $taken } | complete).exit_code != 0 { return "" }
    file-trim $taken
}

def themes []: nothing -> table<name: string, wallpaper: string> {
    let themes = glob ($THEMES | path join "*.json") | sort
        | each {|f| {name: ($f | path parse | get stem), wallpaper: (open $f).wallpaper} }
    assert ($themes | is-not-empty) $"themes: none in ($THEMES)"
    assert ($DERIVED not-in $themes.name) $"themes: one named ($DERIVED) would read as the wallpaper's own palette"
    assert ($themes.wallpaper | all { $in != "" and "/" not-in $in }) "themes: a wallpaper is no file name, the picks compare it as one"
    $themes
}

# A pick: a bare theme name is that theme on its wallpaper, anything else a wallpaper under the palette derived from it.
export def pick-resolve [pick: string, themes: table]: nothing -> record<wallpaper: string, palette: string> {
    assert ($DERIVED not-in $themes.name) $"pick-resolve: a theme named ($DERIVED) could not be told from a derived palette"
    let theme = $themes | where name == $pick | get --optional 0
    if $theme != null { {wallpaper: $theme.wallpaper, palette: $theme.name} } else { {wallpaper: $pick, palette: $DERIVED} }
}

# The record of the last picks with one more in front: a named palette is a theme pick, a derived one a wallpaper pick.
export def recent-add [recent: record, file: string, palette: string]: nothing -> record {
    assert ($file != "") $"recent-add: a pick without a wallpaper, palette ($palette)"
    assert ($palette != "") $"recent-add: a pick without a palette, wallpaper ($file)"
    let kind = if $palette == $DERIVED { "wallpapers" } else { "themes" }
    let pick = if $palette == $DERIVED { $file } else { $palette }
    let now = $recent | upsert $kind ([$pick] ++ ($recent | get --optional $kind | default [] | where $it != $pick) | first $RECENT_KEPT)
    let picks = $now | get $kind
    assert (($picks | first) == $pick) $"recent-add: ($pick) is not the newest of the ($kind)"
    assert (($picks | length) <= $RECENT_KEPT) $"recent-add: ($picks | length) ($kind) kept, wanted ($RECENT_KEPT)"
    assert (($now | reject $kind) == ($recent | reject --optional $kind)) $"recent-add: a pick of the ($kind) changed another list"
    $now
}

def recent-record [file: string, palette: string]: nothing -> nothing {
    let path = xdg state dotfiles $RECENT
    assert ($file | str starts-with "/") $"recent-record: ($file) is no path, the picker could not find it again"
    let recent = try { open $path | into record } catch { {} }
    mkdir ($path | path dirname)
    recent-add $recent $file $palette | to json | save-atomic $path
}

# The palette a wallpaper keeps without a new pick: the recorded one, else the theme naming the file, else derived.
export def palette-kept [recorded: string, wallpaper: string, themes: table]: nothing -> string {
    assert ($themes | is-not-empty) "palette-kept: without themes a recorded one reads as removed"
    if $recorded == $DERIVED or $recorded in $themes.name { return $recorded }
    let kept = $themes | where wallpaper == ($wallpaper | path basename) | get name.0? | default $DERIVED
    assert ($kept != "") $"palette-kept: the theme on ($wallpaper) has no name"
    $kept
}

# The theme in effect by name, "pywal" for a derived palette.
export def theme-get []: nothing -> string { palette-kept (recorded) (wallpaper-get) (themes) }

# What wallust derives from a wallpaper, rendered into dir so nothing live is written before conditioning.
export def derive [file: path, dir: path]: nothing -> record {
    assert ($file | str starts-with "/") $"derive: ($file) depends on the directory this runs in"
    # wallust writes what its templates name: rendered beside the live ones it would recolor before conditioning
    assert not ($dir | str starts-with (xdg config wallust)) $"derive: ($dir) is wallust's own config"
    let out = $dir | path join raw.json
    mkdir ($dir | path join templates)
    cp $COLORS_TEMPLATE ($dir | path join templates colors.json)
    let config = open (xdg config wallust wallust.toml)
    if "palette" not-in $config { error make {msg: "wallust.toml names no palette, wallust would pick by its own default"} }
    $config | upsert templates {json: {template: colors.json, target: $out, pywal: true}} | to toml
    | save --force ($dir | path join wallust.toml)
    ^wallust run -s -q -d $dir $file
    let derived = open $out
    let colors = $derived.colors? | default {} | columns | length
    if $colors != 16 { error make {msg: $"wallust derived ($colors) colours from ($file), wants 16"} }
    $derived
}

# magick's `histogram:info:` lines as colours with their pixel counts.
export def picture-parse []: string -> table<rgb: list<float>, count: int> {
    $in | lines | parse --regex '^\s*(?<count>\d+):.*?#(?<hex>[0-9A-Fa-f]{6})'
    | each { {rgb: ($in.hex | hex-to-rgb), count: ($in.count | into int)} }
}

# The picture's colours for `condition-derived`, first frame at 64x64 in 16; empty when magick cannot read it.
def picture-colors [file: path]: nothing -> table<rgb: list<float>, count: int> {
    assert ($file | str starts-with "/") $"picture-colors: magick could read ($file) as a format or an option"
    let read = do {
        ^magick -define jpeg:size=128x128 $"($file)[0]" -resize "64x64!" -depth 8 -colors 16 -format "%c" histogram:info:-
    } | complete
    if $read.exit_code == 0 { $read.stdout | picture-parse } else { [] }
}

# The wallpaper's derived palette, conditioned, applied the way a theme is.
export def derived-apply [file: path]: nothing -> nothing {
    assert ($file | str starts-with "/") $"derived-apply: ($file) depends on the directory this runs in"
    tmp-dir-run {|dir|
        let scheme = $dir | path join derived.json
        let raw = derive $file $dir
        let conditioned = $raw | condition-derived (picture-colors $file)
        assert ($conditioned.special.background == $raw.special.background) "derived-apply: every slot was held to another background"
        $conditioned | to json | save $scheme
        ^wallust cs -s -q --wallpaper $file $scheme
    }
}

# False when a newer request arrived. A theme's font applies only when the wallpaper or the palette changes.
def recolor [file: path, palette: string]: nothing -> bool {
    # before the first effect: a switch that stops half way leaves the new wallpaper under the old palette
    assert ($file | str starts-with "/") $"recolor: ($file) depends on the directory this runs in"
    assert ($file != (wal wallpaper)) "recolor: the wallpaper link would point to itself"
    assert ("/" not-in $palette) $"recolor: ($palette) is a path, not a theme's name"
    if (wal wallpaper | path type) == dir { error make {msg: $"(wal wallpaper) is a directory, the link would land in it"} }
    if $palette != $DERIVED and not ($THEMES | path join $"($palette).json" | path exists) {
        error make {msg: $"no theme named ($palette)"}
    }
    if not ($file | path exists) { error make {msg: $"wallpaper not found: ($file)"} }
    let switched = (wallpaper-get) != ($file | path expand) or (theme-get) != $palette
    mkdir (wal)
    ^ln -sfn $file (wal wallpaper)
    $"($file)\n" | save --force (wal wallpaper_path)

    # a shell that is down shows the wal/wallpaper link when it starts
    if (which quickshell | is-not-empty) {
        let set = shell-call background set $file | complete
        if $set.exit_code != 0 and $set.stderr !~ "No running instances" {
            print --stderr $"theme: quickshell background set: ($set.stderr | str trim)"
        }
    }

    if $palette == $DERIVED { derived-apply $file } else {
        # by path: wallust matches a name as a prefix, gruvbox-dark would also match gruvbox-dark-soft
        let theme = $THEMES | path join $"($palette).json"
        ^wallust cs -s -q --wallpaper $file $theme
        let font = open $theme | get font? | default ""
        if $switched and $font != "" { font-save {family: $font} }
    }

    $"($palette)\n" | save --force (wal $RECORD)
    assert ((recorded) == $palette) $"recolor: ($RECORD) holds (recorded), not ($palette)"
    not (request-pending)
}

# The unit's body: the newest request, one per run; dot-theme.path starts the next run for a request written meanwhile.
export def theme-serve []: nothing -> nothing {
    let request = request-take
    if $request == "" { return }
    assert (($request | lines | length) <= 3) $"theme-serve: a request is wallpaper, palette and nonce, not ($request)"
    assert ($INTERNAL | path exists) $"theme-serve: no ($INTERNAL) to run the theme verbs"
    let file = $request | lines | first
    let palette = $request | lines | get --optional 1

    # a failed verb is the theme apply's own report; the run still succeeds, so dot-theme.service keeps a newer request
    try {
        if $palette == null { error make {msg: "the request names no palette"} }
        if (recolor $file $palette) { ^nu --no-config-file $INTERNAL theme apply $file }
    } catch {|e|
        print --stderr $"theme: ($file | path basename): ($e.msg)"
        notify dotfiles "Theme not applied" $"($file | path basename): ($e.msg)" | ignore
    }
}

export def wallpaper-get []: nothing -> string {
    let file = try { ^readlink -f (wal wallpaper) | str trim } catch { "" }
    assert ($file == "" or ($file | str starts-with "/")) $"wallpaper-get: ($file) is not absolute"
    $file
}

# Wallpapers fitting the largest monitor in physical pixels, rotation swapping the axes.
export def wallpaper-list []: nothing -> list<string> {
    let screen = try { ^hyprctl monitors -j | from json } catch { [] }
        | each { if $in.transform mod 2 == 1 { [$in.height $in.width] } else { [$in.width $in.height] } }
        | sort-by { $in.0 * $in.1 } | last
    let all = ^$LIST ...(if $screen == null { [] } else { [--screen $"($screen.0)x($screen.1)"] }) | lines
    assert ($all | all { str starts-with "/" }) "wallpaper-list: a relative path would be looked up as a wallpaper's name"
    assert (($all | uniq --repeated) == []) "wallpaper-list: a wallpaper is listed twice"
    $all
}

# Newest request wins, one switch at a time; before the unit exists (first apply) it runs inline.
def request [wallpaper: string, palette: string, sync: bool, --pick]: nothing -> nothing {
    assert ($palette != "") $"request: ($wallpaper) without a palette"
    let file = if ($wallpaper | str contains "/") { $wallpaper } else {
        wallpaper-resolve $wallpaper | default { error make {msg: $"no wallpaper named ($wallpaper)"} }
    } | path expand

    if not ($file | path exists) { error make {msg: $"wallpaper not found: ($file)"} }
    # the request is read by lines
    if "\n" in $file { error make {msg: $"wallpaper with a line break in its name: ($file)"} }
    if ($file | path type) != file { error make {msg: $"wallpaper is no file: ($file)"} }
    if $pick { recent-record $file $palette }
    $"($file)\n($palette)\n(random uuid)\n" | save-atomic (request-file)

    if (do { ^systemctl --user cat $UNIT } | complete).exit_code != 0 {
        theme-serve
        return
    }

    # a start joins a running run and returns when it ends
    if not $sync { return }

    for _ in 1..$REQUEST_ROUNDS_MAX {
        let started = do { ^systemctl --user start $UNIT } | complete

        if $started.exit_code != 0 {
            error make {msg: $"wallpaper: switching to ($file) failed, journalctl --user -u ($UNIT)"}
        }

        if not (request-pending) { return }
    }
    if (request-pending) { error make {msg: $"wallpaper: ($REQUEST_ROUNDS_MAX) newer requests came, ($file) is not the last"} }
}

# A pick: `dot theme <name>`, the picker's two tabs.
export def theme-set [pick: string, --sync]: nothing -> nothing {
    if $pick == "" { error make {msg: "no theme or wallpaper named"} }
    let to = pick-resolve $pick (themes)
    request --pick $to.wallpaper $to.palette $sync
}

# This wallpaper under what is in effect: every rerun without a new pick (a font change, an apply).
export def wallpaper-set [wallpaper: string, --sync]: nothing -> nothing {
    if $wallpaper == "" { error make {msg: "no wallpaper to set, none is in effect"} }
    request $wallpaper (palette-kept (recorded) $wallpaper (themes)) $sync
}

export def wallpaper-random [--sync]: nothing -> nothing {
    let all = wallpaper-list
    if ($all | is-empty) { error make {msg: "no eligible wallpaper"} }
    request --pick ($all | shuffle | first) $DERIVED $sync
}

export def wallpaper-pick []: nothing -> nothing {
    let picked = do { wallpaper-list | str join "\n" | ^$PICK } | complete
    if $picked.exit_code != 0 { error make {msg: ($picked.stderr | str trim | default --empty "no eligible wallpaper")} }
    let file = $picked.stdout | str trim

    if $file == "" {
        print "wallpaper: none picked"
        return
    }

    assert ($file | str starts-with "/") $"wallpaper-pick: the picker printed no path: ($file)"
    request --pick $file $DERIVED false
}
