use module.nu *
use std/assert
use ini.nu [ini-apply ini-rows]
use ../../core/nas/scripts/vendor.nu [nas-vendor-dir nas-vendor-newer]
use ../../core/wallust/scripts/font.nu [font-load]
use scripts/pd2-pin.nu [S14_URL]
# the update verb lives with the pin; it shadows nushell's update in this file, which therefore never calls that one
export use scripts/pd2-pin.nu [update]

# Diablo II on d2launcher's wine: median xl, plain lord of destruction and both project diablo 2 seasons.
# no wine: desktop/applications' wine-staging conflicts with it; volatile: a newer copy on the NAS is no local input
export const meta = {packages: {pacman: [curl gamescope jq libnotify unzip wmctrl zenity zip]}, volatile: true}

const URL = "https://github.com/murkl/d2launcher.git"
const COMMIT = "73d6d145f1b8fd228fe7ac1263c4f4230d37ebea" # 4.1.3, 2025-01-29
const HERE = path self .

# d2launcher's own wine (its wine_native_url at COMMIT); valve's tree reports itself as wine-5.12-15359-g492470267af
const WINE_URL = "https://github.com/Kron4ek/Wine-Builds/releases/download/7.0-5-proton/wine-7.0-5-proton-amd64.tar.xz"
const WINE_SHA256 = "fbfddbab42be0f3c6d9f6f0b9b899a8503e50358bde659621a83fbe7ca83bbca" # released 2022-11-24
const WINE_TOP = "wine-7.0-5-proton-amd64"

const VENDOR_LINKED = [patches backup bin]
# about 6 GB: minutes at home, far longer over wireguard
const VENDOR_COPY_TIMEOUT = 60min
const BASE_MARKER = "d2exp.mpq"
const PD2_DIR = "ProjectD2"
const BASE_IN_PREFIX = "drive_c/Program Files (x86)/Diablo II"
const PATCH_VERSION = "d2launcher-patch.version"
const D2_EXE = "Diablo II.exe"
const D2_ARGS = "-3dfx"
const MXL_MANIFEST = "https://launcher.median-xl.com/mxl/release/public/manifest"
const MXL_FILES = "https://get.median-xl.com/"
const RESOLUTION_FALLBACK = {desktop: "3840x2160", laptop: "1920x1080"}
const SAVE_KEY = 'HKCU\Software\Blizzard Entertainment\Diablo II'
const GAMES_DIR = "sync/games/d2"
# plain lord of destruction keeps its characters here once the dir exists; dot never creates dirs in ~/sync
const VANILLA_SAVE = "Save-LoD"
const PD2_MARKER = "ProjectDiablo.dll"
const PD2_SIZE = {w: 1068, h: 600}
const S14_SAVE = "Save-S14"

export const options = {
    base_dir: {
        type: path?
        default: null
        doc: "A Diablo II: Lord of Destruction install the game dir is seeded from; detected in the lutris prefixes"
        label: "Diablo II install"
        scope: user
    }
    resolution: {
        type: string?
        default: null
        doc: "The monitor the render size derives from, WxH; detected from the focused monitor"
        label: "Resolution"
    }
    render_size: {
        type: string?
        default: null
        doc: "The 4:3 size the game renders at inside gamescope, WxH; the monitor's full height by default"
        label: "Render size"
    }
    upscale_filter: {
        type: string
        default: linear
        doc: "gamescope's upscale filter for every Diablo II launcher, -F"
        label: "Upscale filter"
        choices: [linear nearest fsr nis pixel]
    }
    pd2_game_dir: {
        type: path?
        default: null
        doc: "The project diablo 2 season 3 ProjectD2 dir; detected under ~/sync/games/d2"
        label: "Project Diablo 2 S3 install"
        scope: user
    }
    pd2_save_dir: {
        type: path?
        default: null
        doc: "Season 3's single player saves (.d2s, plugy's .d2x and .sss); detected as Save beside the install"
        label: "S3 save dir"
        scope: user
    }
    pd2_s14_save_dir: {
        type: path?
        default: null
        doc: "Season 14's single player saves and shared stash; detected as ~/sync/games/d2/Save-S14 when it exists"
        label: "S14 save dir"
        scope: user
    }
}

def install-dir []: nothing -> path {
    let dir = xdg data d2launcher
    assert ($dir != (home-dir)) $"install-dir: the checkout ($dir) is the script's state dir, a fetch would reset it"
    $dir
}

# SCRIPT_HOME_DIR is hardcoded in the script; base/xdg's RECLAIM moves it to ~/.config/d2launcher behind a link.
def home-dir []: nothing -> path { $nu.home-dir | path join .d2launcher }

def games-dir []: nothing -> path {
    assert ($GAMES_DIR | str starts-with "sync/") $"games-dir: ($GAMES_DIR) is outside ~/sync, the saves would have no copy"
    $nu.home-dir | path join $GAMES_DIR
}

# True when dot builds the vendor dir; the owner's is a local copy of the NAS's (wine never runs off the share).
def vendor-own []: nothing -> bool { not (profile-has secrets) }

def vendor-dir []: nothing -> path {
    let vendor = xdg data d2launcher-vendor
    assert ($vendor != (install-dir)) $"vendor-dir: ($vendor) is the launcher's checkout"
    $vendor
}

# The owner's copy source on the NAS, null while it is away.
def vendor-source []: nothing -> any {
    let nas = nas-vendor-dir
    let source = if $nas != null and ($nas | path join d2launcher | path type) == dir { $nas | path join d2launcher }
    assert ($source != (vendor-dir)) $"vendor-source: ($source) is the local copy itself"
    $source
}

def prefix-dir []: nothing -> path {
    assert ("wineprefix" not-in $VENDOR_LINKED) "prefix-dir: vendor-copy would replace the wine prefix with the NAS's"
    vendor-dir | path join wineprefix
}

def game-dir []: nothing -> path {
    assert ("bin" in $VENDOR_LINKED) "game-dir: bin is not linked, the game would land outside the vendor dir"
    home-dir | path join bin diablo2
}

# The launcher's own wine (5.12): 1.13c game.exe overflows its stack under the system's wine-staging.
def wine-bin []: nothing -> path { home-dir | path join bin wine bin wine }

# Fetched into dot's own vendor dir only: the owner's copy brings its own.
def wine-fetch-decl []: nothing -> list<record> {
    if not (vendor-own) { return [] }
    assert ($WINE_SHA256 =~ '^[0-9a-f]{64}$') $"wine-fetch-decl: ($WINE_SHA256) is no sha256"
    assert equal ($WINE_URL | path basename) $"($WINE_TOP).tar.xz" "wine-fetch-decl: the archive's name and its top dir differ"
    fetch-file $WINE_URL $WINE_SHA256 (vendor-dir | path join bin wine) --extract $WINE_TOP
}

# lutris prefixes first, then ~/sync/games/d2 (a fresh install has no lutris entry)
def lod-detect []: nothing -> any {
    assert (not ($BASE_IN_PREFIX | str starts-with "/")) $"lod-detect: ($BASE_IN_PREFIX) would replace the prefix it is joined to"
    let games = xdg data lutris games
    let lutris = glob ($games | path join *.yml)
        | each {|f| try { open $f | get --optional game.prefix } catch { null } } | compact
    let synced = glob (games-dir | path join * drive_c) | path dirname

    $lutris ++ $synced | each { path expand | path join $BASE_IN_PREFIX }
        | where { path join $BASE_MARKER | path exists } | get --optional 0
}

# The LoD install at base; null when unset or without d2exp.mpq (a stale base_dir), so trees on it are skipped.
def lod-base [base: any]: nothing -> any {
    if $base != null and ($base | path join $BASE_MARKER | path exists) { $base }
}

export def detect [cfg: record]: nothing -> record {
    let monitor = monitors-live | sort-by focused --reverse | get --optional 0
    let pd2_game = glob (games-dir | path join * $PD2_MARKER) | get --optional 0 | if $in == null { null } else { path dirname }
    let pd2_save = if $pd2_game == null { null } else { $pd2_game | path dirname | path join Save }
    let s14 = games-dir | path join $S14_SAVE

    let found = {
        base_dir: (lod-detect)
        resolution: (if $monitor == null { null } else { $"($monitor.width)x($monitor.height)" })
        pd2_game_dir: $pd2_game
        pd2_save_dir: (if $pd2_save != null and (glob ($pd2_save | path join *.d2s) | is-not-empty) { $pd2_save })
        pd2_s14_save_dir: (if ($s14 | path exists) { $s14 })
    }

    assert ($found | columns | all { $in in ($options | columns) }) $"detect: ($found | columns) names no option"
    assert ($found.pd2_save_dir != $s14) $"detect: season 3 would save into season 14's ($s14)"
    assert ($found.pd2_game_dir != null or $found.pd2_save_dir == null) "detect: season 3 saves without its game"
    $found
}

export def link [cfg: record] {
    assert ($COMMIT =~ '^[0-9a-f]{40}$') $"link: ($COMMIT) is no full commit, a branch or tag moves"
    assert ($VENDOR_LINKED | all { ($in | path basename) == $in }) $"link: ($VENDOR_LINKED) leaves the vendor dir"
    let dir = install-dir
    let script = $dir | path join d2launcher
    let vendor = vendor-dir
    let game = game-dir
    let base = lod-base $cfg.base_dir
    let seeded = $game | path join $BASE_MARKER | path exists
    let game_empty = ($game | path type) == dir and (ls $game | is-empty)
    let own = vendor-own
    let source = if $own { null } else { vendor-source }
    assert (not $own or $source == null) $"link: ($source) offered to a vendor dir dot builds itself"
    let copied = $VENDOR_LINKED | all {|d| ($vendor | path join $d | path type) == dir }
    let want = if $source == null { "" } else { patch-version $source }
    let behind = not $copied or (nas-vendor-newer (patch-version $vendor) $want)

    if not $own and $source == null and not $copied {
        log-note "d2launcher: the NAS vendor dir is not reachable and there is no local copy yet; apply again at home"
    }

    if $cfg.base_dir != null and $base == null {
        log-note $"d2launcher: base_dir ($cfg.base_dir) holds no ($BASE_MARKER); plain Diablo II and pd2 are skipped"
    }

    let decls = [
        (fetch-git $URL $COMMIT $dir)
        (file-link $script ($nu.home-dir | path join .local bin d2launcher))
        # the script mkdir -p's bin and backup on every run, which fails on a dangling symlink, so seed them first
        (if $own {
            $VENDOR_LINKED ++ [wineprefix] | each {|d|
                let path = $vendor | path join $d
                exec $"d2launcher-vendor-($d)" [mkdir -p $path] --creates $path
            }
        })
        (if $source != null and $behind { step vendor-copy $source --key $want --creates ($vendor | path join bin) --timeout $VENDOR_COPY_TIMEOUT })
        # the saves live in syncthing (backed up with the rest of ~/sync), the prefix only links to them
        (step save-link --done=((save-live | path type) == symlink or not (save-synced | path exists)))
        # only to a dir that exists or a copy this apply makes: the script's mkdir -p fails on a dangling link
        (if $own or $copied or $source != null {
            $VENDOR_LINKED | each {|d| file-link ($vendor | path join $d) (home-dir | path join $d) }
        })
        (wine-fetch-decl)
        (if $own { step game-seed ($base | default "") --done=(not (($base != null and not $seeded) or $game_empty)) })
        (if $own and ($base != null or $seeded) { step mxl-install --network --creates ($game | path join $PATCH_VERSION) })
        (file-text (home-dir | path join d2launcher.conf) (config))
        (game-script (home-dir | path join gamescope.sh) (gamescope-values $cfg))
        (if $own { d2gl-window-decl $cfg })
        # the script forces a migration prompt over a plain d2launcher.desktop; the launcher is a zenity dialog
        (desktop-entry d2launcher.local {
            Name: "Median XL", Icon: ($dir | path join res icon.svg), Exec: $'"($script)"', Type: Application
            Terminal: false, StartupWMClass: zenity
        })
        # wine is there or arrives with this apply: fetched into dot's own vendor dir, or in the owner's NAS copy
        (if $base != null and ((wine-bin | path exists) or $own or $source != null) {
            [(vanilla-decls $cfg $base) (s14-decls $cfg $base) (s3-decls $cfg $base)]
        })
    ]

    let all = $decls | decls-flatten
    let targets = $all | where kind in [file link json] | get target
    assert equal ($targets | uniq) $targets "link: two declarations write one file"
    let recorded = $all | where creates != null or key != null | get target
    assert equal ($recorded | uniq) $recorded "link: two actions share the name their record is kept under"
    assert (not ($targets | any { str starts-with $"(games-dir)/" })) "link: a declaration writes into ~/sync"
    $decls
}

# The environment every wine call of this module runs under: no window system, no debug output.
def wine-env [prefix: path]: nothing -> record {
    assert ($prefix | str starts-with "/") $"wine-env: wine refuses the relative prefix ($prefix)"
    {WINEPREFIX: $prefix, WINEDEBUG: "-all", DISPLAY: "", WAYLAND_DISPLAY: ""}
}

# A game's own tree on this wine (plain LoD, each pd2 season): its prefix, its lord of destruction dir.
def wine-tree [name: string]: nothing -> record {
    assert ($name not-in [d2launcher d2launcher-vendor]) $"wine-tree: ($name) is the launcher's own dir"
    assert ($name !~ '[/.]') $"wine-tree: ($name) leaves the data dir"
    let root = xdg data $name
    {root: $root, prefix: ($root | path join prefix), lod: ($root | path join "Diablo II")}
}

# The LoD base linked into a tree, minus ProjectD2 (a season's own would write through into the base), and the prefix.
def wine-tree-decls [tree: record, base: path]: nothing -> list<record> {
    assert ($base | path join $BASE_MARKER | path exists) $"wine-tree-decls: ($base) holds no ($BASE_MARKER)"
    assert (not ($base | str starts-with $"($tree.root)/")) $"wine-tree-decls: ($base) lies in the tree it would be linked into"
    let env_vars = wine-env $tree.prefix | items {|k, v| $"($k)=($v)" }
    let decls = [
        ...(ls $base | get name | where ($it | path basename) != $PD2_DIR
            | each {|f| file-link $f ($tree.lod | path join ($f | path basename)) })
        (exec $"($tree.root | path basename)-prefix" [env ...$env_vars (wine-bin | path dirname | path join wineboot) --init]
            --creates ($tree.prefix | path join user.reg) --requires (wine-bin))
    ]

    assert ($decls | where kind == exec | all { $in.requires != null }) "wine-tree-decls: the prefix would not wait for its wine"
    let season = $tree.lod | path join $PD2_DIR
    assert ($season not-in ($decls | get target)) $"wine-tree-decls: ($season) would write through into the base"
    $decls
}

# A gamescope launcher from gamescope.sh; values need game, prefix, exe, width, height, filter and name.
def game-script [dest: path, values: record]: nothing -> record {
    assert ($values.width > 0) $"game-script: width ($values.width)"
    assert ($values.height > 0) $"game-script: height ($values.height)"
    assert ($values.filter in $options.upscale_filter.choices) $"game-script: gamescope has no filter ($values.filter)"
    assert ("wine" not-in $values) "game-script: every game runs on this module's wine"
    let all = {wine: (wine-bin | path dirname), args: "", dll_overrides: ""} | merge $values
    let script = file-render ($HERE | path join config gamescope.sh) $dest $all --mode "755"
    # the arguments stand inside the template's single quoted sh -c
    assert ("'" not-in $all.args) $"game-script: ($all.args) would end the script's quoting"
    assert ($all.dll_overrides =~ '^([\w,]+=[nbd,]*)?$') $"game-script: ($all.dll_overrides) is no WINEDLLOVERRIDES"
    assert ($all.name !~ `['"]`) $"game-script: ($all.name) would end the script's quoting"
    assert ($script.content !~ '@[a-z_]+@') $"game-script: ($dest) keeps a placeholder"
    $script
}

def desktop-entry [id: string, keys: record]: nothing -> record {
    assert ($keys | columns | all { $in !~ '[\[=]' }) $"desktop-entry: a key of ($id) opens a group or a value"
    assert ($id !~ '/|\.desktop$') $"desktop-entry: ($id) is no bare id"
    for key in [Name Exec Type] { assert ($key in $keys) $"desktop-entry: ($id) has no ($key)" }
    let lines = $keys | items {|k, v| $"($k)=($v)" } | prepend "[Desktop Entry]"
    let entry = file-text (xdg data applications $"($id).desktop") ($lines | to text)
    assert equal ($entry.content | lines | length) (($keys | columns | length) + 1) $"desktop-entry: a value of ($id) breaks its line"
    $entry
}

# A game's launcher script with its desktop entry <id>.desktop, titled title.
def game-launcher [script: path, id: string, title: string, comment: string, values: record]: nothing -> list<record> {
    assert ($id != "d2launcher.local") "game-launcher: that is the launcher's own entry"
    assert equal ($script | path parse | get extension) sh $"game-launcher: ($script)"
    [
        (game-script $script $values)
        (desktop-entry $id {
            Name: $title, Comment: $comment, Exec: $script, Icon: applications-games, Type: Application, Terminal: false
            Categories: "Game;"
        })
    ]
}

# A save dir the game reads from the registry: set once, waiting for the prefix's wine.
def save-path-decl [prefix: path, save: path]: nothing -> record {
    assert ($prefix != (prefix-dir)) "save-path-decl: median xl saves through save-link, not the registry"
    assert ($save | str starts-with "/") $"save-path-decl: ($save) is not absolute"
    assert (not ($save | str starts-with $"($prefix)/")) $"save-path-decl: ($save) would go with its prefix"
    step save-path $prefix $save --done=(save-path-set $prefix $save) --requires (wine-bin)
}

# A windows path in the prefix's Z: drive, with the trailing separator diablo ii wants.
def z-path [dir: path]: nothing -> string {
    assert ($dir | str starts-with "/") $"z-path: ($dir) is relative, Z: is the root"
    $"Z:($dir | str replace --all '/' '\')\\"
}

def save-path-set [prefix: path, save: path]: nothing -> bool {
    let reg = $prefix | path join user.reg
    if not ($reg | path exists) { return false }
    let want = z-path $save | str replace --all '\' '\\'
    open --raw $reg | str contains $'"Save Path"="($want)"'
}

export def save-path [prefix: string, save: string]: nothing -> nothing {
    # save-path-set reads the key back from user.reg, which holds HKCU alone
    assert ($SAVE_KEY | str starts-with 'HKCU\') $"save-path: ($SAVE_KEY) is not in user.reg"
    assert (wine-bin | path exists) "save-path: ran before its wine was there"
    with-env (wine-env $prefix) {
        ^(wine-bin) reg add $SAVE_KEY /v "Save Path" /t REG_SZ /d (z-path $save) /f | ignore
        ^(wine-bin | path dirname | path join wineserver) -w
    }
}

def vanilla-decls [cfg: record, base: path]: nothing -> list {
    assert ($VANILLA_SAVE not-in [$S14_SAVE Save Save-MedianXL]) $"vanilla-decls: ($VANILLA_SAVE) is another build's save dir"
    let tree = wine-tree diablo2
    let save = games-dir | path join $VANILLA_SAVE
    let title = "Diablo II: Lord of Destruction"

    [
        (wine-tree-decls $tree $base)
        (if ($save | path exists) { save-path-decl $tree.prefix $save })
        # windowed: its direct3d fullscreen mode fails under wine at most sizes
        (game-launcher ($tree.root | path join diablo2.sh) diablo2 $title "Plain Diablo II with Lord of Destruction 1.14d" {
            game: $tree.lod, prefix: $tree.prefix, exe: Game.exe, args: "-w", width: 800, height: 600, name: $title
            filter: $cfg.upscale_filter
        })
    ]
}

# project diablo 2's dll checks that its own dir sits inside a lord of destruction install, hence PD2_DIR in the tree
def season-launcher [cfg: record, season: record, exe: string, id: string, title: string, comment: string]: nothing -> list<record> {
    assert ($exe | str ends-with ".exe") $"season-launcher: ($exe)"
    assert ($id in [pd2 pd2-s3]) $"season-launcher: no season ($id)"
    game-launcher ($season.root | path join pd2.sh) $id $title $comment {
        game: ($season.lod | path join $PD2_DIR), prefix: $season.prefix, exe: $exe, width: $PD2_SIZE.w, height: $PD2_SIZE.h
        name: "Project Diablo II", dll_overrides: "ddraw=n,b", filter: $cfg.upscale_filter
    }
}

def s14-decls [cfg: record, base: path]: nothing -> list {
    let season = wine-tree pd2-s14
    let game = $season.lod | path join $PD2_DIR

    let client = open config/s14-client.nuon

    assert equal ($client.name | uniq --ignore-case) $client.name "s14-decls: a client file is pinned twice"
    assert ($client.name | all { ($in | path basename) == $in }) "s14-decls: a pinned name leaves the client dir"
    assert ($client.sha256 | all { $in =~ '^[0-9a-f]{64}$' }) "s14-decls: a pin is no sha256"
    assert ("Game.exe" in $client.name) "s14-decls: the launcher starts an unpinned Game.exe"
    assert ("ProjectDiablo.json" not-in $client.name) "s14-decls: a pinned ProjectDiablo.json would undo the merged save path"
    assert (not ($S14_URL | str ends-with "/")) $"s14-decls: ($S14_URL) doubles the slash"
    [
        (wine-tree-decls $season $base)
        ($client | each {|f|
            fetch-file $"($S14_URL)/($f.name | url encode)" $f.sha256 ($game | path join $f.name)
        })
        # season 14 reads its save dir from its own settings, not the registry; the game fills in every other key
        (if $cfg.pd2_s14_save_dir != null {
            json-merge ($game | path join ProjectDiablo.json) [(json-set [classic_game_settings other save_path] (z-path $cfg.pd2_s14_save_dir))]
        })
        (season-launcher $cfg $season Game.exe pd2 "Project Diablo II" "Diablo II single player, Project Diablo 2 season 14")
    ]
}

def s3-decls [cfg: record, base: path]: nothing -> list {
    if $cfg.pd2_game_dir == null { return [] }
    let season = wine-tree pd2
    assert ($season.lod | path join $PD2_DIR | $in != $cfg.pd2_game_dir) $"s3-decls: ($cfg.pd2_game_dir) would link to itself"

    [
        (wine-tree-decls $season $base)
        (file-link $cfg.pd2_game_dir ($season.lod | path join $PD2_DIR))
        (if $cfg.pd2_save_dir != null { save-path-decl $season.prefix $cfg.pd2_save_dir })
        (season-launcher $cfg $season PlugY.exe pd2-s3 "Project Diablo II S3" "Diablo II single player, Project Diablo 2 season 3 with PlugY")
    ]
}

# Every key, or the script appends the missing ones.
def config []: nothing -> string {
    let text = [
        $'d2_exe="($D2_EXE)"'
        $'d2_args="($D2_ARGS)"'
        'gui_width="450"'
        'gui_height="420"'
        'update_check="false"'
        'mxl_update_check="true"'
        'mxl_update_channel="public"'
        'd2_stats_tray="true"'
        $'gui_font="(font-load | get family)"'
        $'wineprefix="(prefix-dir)"'
        $"custom_command=\"bash '(home-dir | path join gamescope.sh)'\""
    ] | to text

    let keys = $text | lines | parse --regex '^(?<key>\w+)="[^"]*"$' | get key
    assert equal ($keys | length) ($text | lines | length) "config: a line is no key=\"value\""
    assert equal ($keys | uniq) $keys "config: a key is set twice"
    $text
}

def parse-wxh [text: string]: nothing -> record {
    if $text !~ '^\d+x\d+$' { error make {msg: $"d2launcher: ($text) is no size like 1920x1080"} }
    let size = $text | parse "{w}x{h}" | get 0 | {w: ($in.w | into int), h: ($in.h | into int)}
    if $size.w == 0 or $size.h == 0 { error make {msg: $"d2launcher: the size ($text) is empty"} }
    $size
}

# Height a multiple of 12 (4:3 sides whole and even); with no monitor answering, gamescope.sh's size stays.
def render-size [cfg: record]: nothing -> record {
    assert ("desktop" in $RESOLUTION_FALLBACK) "render-size: a machine without a form factor has no fallback"
    if $cfg.render_size != null { return (parse-wxh $cfg.render_size) }
    let script = home-dir | path join gamescope.sh

    let kept = if $cfg.resolution == null and ($script | path exists) {
        open --raw $script | parse --regex 'gamescope -w (?<w>\d+) -h (?<h>\d+)' | get --optional 0
    }

    if $kept != null { return (parse-wxh $"($kept.w)x($kept.h)") }
    let fallback = $RESOLUTION_FALLBACK | get --optional ($env.FORM_FACTOR? | default desktop) | default $RESOLUTION_FALLBACK.desktop
    let h = (parse-wxh ($cfg.resolution | default $fallback)).h | $in - ($in mod 12)
    let size = {w: ($h // 3 * 4), h: $h}
    assert equal ($size.w * 3) ($size.h * 4) $"render-size: ($size | to nuon) is not 4:3"
    $size
}

def gamescope-values [cfg: record]: nothing -> record {
    let size = render-size $cfg
    {
        game: (game-dir), prefix: (prefix-dir), width: $size.w, height: $size.h, args: $D2_ARGS
        exe: (game-dir | path join $D2_EXE), name: "Diablo II", filter: $cfg.upscale_filter
    }
}

# gamescope paces the frames; d2gl's own vsync on top adds frames of cursor lag
def d2gl-screen-keys [width: string, height: string]: nothing -> record {
    assert ($width =~ '^\d+$') $"d2gl-screen-keys: width ($width)"
    assert ($height =~ '^\d+$') $"d2gl-screen-keys: height ($height)"
    {Screen: {window_width: $width, window_height: $height, centered_window: "true", vsync: "false"}}
}

def d2gl-ini-text []: nothing -> string {
    let ini = game-dir | path join d2gl.ini
    if ($ini | path exists) { open --raw $ini } else { "" }
}

def d2gl-window-decl [cfg: record]: nothing -> list<record> {
    if not (game-dir | path join $PATCH_VERSION | path exists) { return [] }
    let size = render-size $cfg
    let width = $size.w | into string
    let height = $size.h | into string
    let want = (d2gl-screen-keys $width $height).Screen
    let have = ini-rows (d2gl-ini-text) | where section == Screen and key != null
        | reduce --fold {} {|r, acc| $acc | upsert ($r.key | str trim) ($r.value | str trim) }
    assert ($want | values | all { ($in | describe) == string }) "d2gl-window-decl: a non-string never equals the ini's text"
    let set = $want | columns | all {|k| ($have | get --optional $k) == ($want | get $k) }

    [(step d2gl-window $width $height --done=$set)]
}

export def d2gl-window [width: string, height: string]: nothing -> nothing {
    assert (game-dir | path join $PATCH_VERSION | path exists) "d2gl-window: median xl is not installed"
    d2gl-ini-text | ini-apply (d2gl-screen-keys $width $height) false | save --force (game-dir | path join d2gl.ini)
    let saved = ini-rows (d2gl-ini-text) | where section == Screen and key == window_width | get --optional 0.value
    assert equal $saved $width "d2gl-window: d2gl.ini does not read back"
}

def patch-version [dir: path]: nothing -> string {
    assert ($dir | str starts-with "/") $"patch-version: ($dir) is not absolute"
    file-trim ($dir | path join bin diablo2 $PATCH_VERSION)
}

# Each dir swapped in whole, so a NAS drop mid-copy keeps the old one; cifs and ignorePerms drop wine's execute bit.
export def vendor-copy [source: string]: nothing -> nothing {
    assert (not (vendor-own)) "vendor-copy: dot builds this vendor dir itself"
    let vendor = vendor-dir
    # an interrupted copy must stay behind the NAS: the patch version lies in bin, so bin lands last
    assert equal ($VENDOR_LINKED | last) bin "vendor-copy: bin before the rest"
    assert ($source | str starts-with "/") $"vendor-copy: ($source) is not absolute"
    assert ($source != $vendor) $"vendor-copy: ($source) onto itself"
    mkdir $vendor

    for d in $VENDOR_LINKED {
        let part = $vendor | path join $"($d).part"
        rm --recursive --force $part
        ^cp --recursive --preserve=mode,timestamps --reflink=auto ($source | path join $d) $part
        let wine = glob ($part | path join wine bin *)
        if ($wine | is-not-empty) { ^chmod +x ...$wine }
        rm --recursive --force ($vendor | path join $d)
        mv $part ($vendor | path join $d)
    }

    assert ($VENDOR_LINKED | all {|d| ($vendor | path join $d | path type) == dir }) $"vendor-copy: ($vendor) misses a dir"
    assert (glob ($vendor | path join *.part) | is-empty) $"vendor-copy: ($vendor) keeps a part"
}

# MedianXL's save dir in the prefix; dot links it to the synced one and never creates or fills that
def save-live []: nothing -> path { prefix-dir | path join drive_c users steamuser AppData Roaming MedianXL save }
def save-synced []: nothing -> path { games-dir | path join Save-MedianXL }

export def save-link []: nothing -> nothing {
    assert ((save-live) != (save-synced)) "save-link: the save dir would link to itself"
    sync-link (save-live) (save-synced) d2launcher --same
}

# The launcher asks for the game dir only while bin/diablo2 is missing, so an empty one cannot start.
export def game-seed [base: string]: nothing -> nothing {
    let game = game-dir
    assert ($base == "" or ($base | str starts-with "/")) $"game-seed: ($base) is not absolute"
    assert ($base != $game) $"game-seed: ($base) onto itself"
    if $base != "" and ($base | path join $BASE_MARKER | path exists) {
        mkdir $game
        let files = ls $base | where type == file | get name
        ^cp --reflink=auto --no-clobber ...$files $game
        assert ($game | path join $BASE_MARKER | path exists) $"game-seed: ($game) got no ($BASE_MARKER)"
    } else if ($game | path type) == dir and (ls $game | is-empty) {
        ^rmdir $game
    }
}

export def mxl-install []: nothing -> nothing {
    assert (vendor-own) "mxl-install: the owner's game comes from the NAS"
    assert ("patches" in $VENDOR_LINKED) "mxl-install: patches is not linked, the zip would land outside the vendor dir"
    # without it a host that only starts like this one passes the check below
    assert ($MXL_FILES | str ends-with "/") $"mxl-install: ($MXL_FILES) has no end"
    assert ($MXL_MANIFEST | str starts-with "https://") $"mxl-install: ($MXL_MANIFEST) is not https"
    let game = game-dir
    let manifest = http get $MXL_MANIFEST

    # the manifest names the files and the host they come from, so neither may point anywhere else
    if not ($manifest.location | str starts-with $MXL_FILES) {
        error make {msg: $"mxl: manifest location ($manifest.location) is not on ($MXL_FILES)"}
    }

    let bad = $manifest.files.name | where {|f| ($f | path basename) != $f or $f in [. ..] }

    if ($bad | is-not-empty) {
        error make {msg: $"mxl: manifest file names leave the download dir: ($bad | str join ', ')"}
    }

    if $manifest.tag !~ '^[A-Za-z0-9._-]+$' {
        error make {msg: $"mxl: manifest tag '($manifest.tag)' is no plain name"}
    }

    let name = $"d2launcher-mxl-($manifest.tag)"
    let zip = home-dir | path join patches $"($name).zip"

    if not ($zip | path exists) {
        tmp-dir-run {|tmp|
            for file in $manifest.files {
                let out = $tmp | path join $file.name
                (^curl -fsSL --get $manifest.location --data-urlencode $"type=($manifest.channel)"
                    --data-urlencode $"tag=($manifest.tag)" --data-urlencode $"file=($file.name)" -o $out)
                # the manifest carries a sha1 per file: catches a truncated or swapped download, not a hostile server
                let sum = ^sha1sum $out | split row " " | first

                if $file.sha1? != null and $sum != $file.sha1 {
                    error make {msg: $"mxl: ($file.name) has sha1 ($sum), the manifest says ($file.sha1)"}
                }
            }

            # zip adds to an archive that exists: a part an interrupted run left behind is cleared first
            rm --force $"($zip).part"
            do { cd $tmp; ^zip -q -r -0 $"($zip).part" . }
            mv $"($zip).part" $zip
        }
    }

    assert ($zip | path exists) $"mxl-install: ($zip) was not packed"
    ^unzip -q -o (install-dir | path join res d2-patch.zip) -d $game
    ^unzip -q -o $zip -d $game

    $name | save --force ($game | path join $PATCH_VERSION)
}
