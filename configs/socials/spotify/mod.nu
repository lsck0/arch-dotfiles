use module.nu *
use std/assert
use ini.nu [ini-rows]
use ../../core/wallust/scripts/palette.nu [
    RADIUS_PX SHADE_CHROME SHADE_CURRENT accent-app condition-bg dim-toward lift palette-rgb readable-on rgb-to-hex
    selection-pair semantic shade
]
use ../../core/wallust/scripts/font.nu [font-load]
use scripts/hook/spicetify-apply.nu [apply-pending]
use scripts/spotify-reload.nu [DEVTOOLS_PORT]
use ../../base/nftables/mod.nu [DEVTOOLS_DIR devtools-guard devtools-port-args]

const DEVTOOLS_NAME = "spotify"

# the guard file appearing (the system layer, after this) re-plans the devtools port
export const meta = {
    packages: {pacman: [spicetify-cli spotify spotify-player unzip websocat]}, inputs: [$"($DEVTOOLS_DIR)/($DEVTOOLS_NAME).nft"]
}

export const options = {
    adblock: {type: bool, default: true, doc: "Inject spicetify's adblock extension", label: "Adblock", scope: user}
    music_videos_hidden: {type: bool, default: true, doc: "Inject the extension that hides music videos", label: "Hide music videos", scope: user}
    cache_mb: {
        type: int
        default: 2048
        doc: "Megabytes of streamed audio spotify keeps in ~/.cache/spotify (storage.size); unset it grows with the disk"
        label: "Cache size (MB)"
        min: 512
        scope: user
    }
}

const THEMES_URL = "https://github.com/spicetify/spicetify-themes.git"
const THEMES_COMMIT = "176fdc7b334c3579475edc3f17452bf87f53d51b" # committed 2026-11-09

const THEME_INI = "Themes/wal/color.ini"
const THEME_CSS = "Themes/wal/user.css"
const EXTENSIONS = {adblock: adblock.js, music_videos_hidden: no-music-videos.js}
const SETTINGS = [
    [section key value];
    [Setting current_theme wal] [Setting color_scheme pywal] [AdditionalOptions experimental_features "0"]
    [Setting overwrite_assets "1"] [Preprocesses remove_rtl_rule "0"]
]

def spicetify-dir []: nothing -> path {
    let dir = xdg config spicetify
    assert (($dir | path split | first) == "/") $"spicetify-dir: ($dir) is not absolute"
    $dir
}

export def link [cfg: record] {
    assert ($THEMES_COMMIT =~ '^[0-9a-f]{40}$') $"spotify link: the themes are not at a full commit: ($THEMES_COMMIT)"
    assert ($cfg.cache_mb >= $options.cache_mb.min) $"spotify link: a cache of ($cfg.cache_mb) MB is under its minimum"
    assert ("scripts/spotify-launch.nu" | path exists) "spotify link: the desktop entry would start a script the module does not have"
    let themes = spicetify-dir | path join Themes

    let base = [
        (fetch-git $THEMES_URL $THEMES_COMMIT $themes)
        # spotify's slider is its stream's channel volume; a restored stream volume under it caps max volume
        (file-copy config/wireplumber.conf (xdg config wireplumber wireplumber.conf.d spotify.conf))
    ]

    if (package-version spotify) == null { return $base }
    let prefs = xdg config spotify prefs
    let extensions = extensions-wanted $cfg
    let files_missing = $extensions | where {|e| not ($"config/($e)" | path exists) }
    assert equal $files_missing [] "spotify link: an extension has no file in config"
    let configured = configure-done $extensions
    # without the port spotify-reload skips
    let port = devtools-port-args $DEVTOOLS_NAME $DEVTOOLS_PORT

    [
        $base
        # spicetify's first run reads spotify's prefs; an empty one stands in before spotify's first start
        (exec spotify-prefs [install -D --mode 644 /dev/null $prefs] --creates $prefs)
        # spotify writes its prefs back on exit, so a change lands once it is closed when this runs
        (ini-merge $prefs {"": {storage.size: $cfg.cache_mb}})
        (files-into (spicetify-dir | path join Extensions) ...($extensions | each { $"config/($in)" }))
        (step configure ...$extensions --done=$configured)
        (desktop-exec spotify.desktop spotify --command $"($env.PWD)/scripts/spotify-launch.nu" --args $port)
        # the uwsm service the entry launches as; the template's drop-in reaches every instance
        (dropin app-Hyprland-spotify@.service services/kill-mixed.conf)
        (exec spicetify-apply [./scripts/hook/spicetify-apply.nu] --done=($configured and not (apply-pending)))
        # --permanent also runs it on every login: an upgrade while logged out fires no path unit
        (user-hook spicetify-apply scripts/hook/spicetify-apply.nu --permanent --watch [
            "%h/.config/spotify/prefs" "/opt/spotify/Apps/xpui.spa"
        ])
    ]
}

# CDP on DEVTOOLS_PORT has no auth: fw-devtools (base/nftables) keeps every uid but the desktop owners' off it
export def system [cfg: record] {
    assert ($DEVTOOLS_PORT > 1023) $"spotify system: ($DEVTOOLS_PORT) is a privileged port, spotify runs as a user"
    assert ($DEVTOOLS_PORT != 9222) $"spotify system: ($DEVTOOLS_PORT) is every chromium's own devtools port"
    devtools-guard $DEVTOOLS_NAME $DEVTOOLS_PORT
}

def extensions-wanted [cfg: record]: nothing -> list<string> {
    let undeclared = $EXTENSIONS | columns | where $it not-in ($options | columns)
    assert equal $undeclared [] "extensions-wanted: an extension has no option"
    $EXTENSIONS | items {|option, file| if ($cfg | get $option) { $file } } | compact
}

# Whether config-xpui.ini already holds what configure sets, read from the file instead of spicetify.
def configure-done [wanted: list<string>]: nothing -> bool {
    let unknown = $wanted | where $it not-in ($EXTENSIONS | values)
    assert equal $unknown [] "configure-done: configure would never remove an extension EXTENSIONS lacks"
    let ini = spicetify-dir | path join config-xpui.ini
    if not ($ini | path exists) { return false }
    let rows = ini-rows (open --raw $ini) | where key != null | select section key value
    let extensions = $rows | where section == AdditionalOptions and key == extensions | get --optional 0.value | default ""
        | split row "|"
    let unwanted = $EXTENSIONS | values | where $it not-in $wanted

    ($SETTINGS | all {|s| $s in $rows }) and ($wanted | all { $in in $extensions }) and ($unwanted | all { $in not-in $extensions })
}

export def configure [...wanted: string]: nothing -> nothing {
    let unknown = $wanted | where $it not-in ($EXTENSIONS | values)
    assert equal $unknown [] "configure: an extension EXTENSIONS lacks is never enabled"
    assert equal ($SETTINGS.key | uniq) $SETTINGS.key "configure: a setting is set twice"
    let settings = $SETTINGS | each {|s| [$s.key $s.value] } | flatten
    # remove_rtl_rule on also strips the [dir=ltr] rules spotify's spacing lives in
    ^spicetify config ...$settings o> /dev/null
    # `config extensions` toggles an entry, so only when absent; a trailing - removes one
    let enabled = ^spicetify config extensions | lines | str trim | where $it != ""

    for ext in ($EXTENSIONS | values) {
        if $ext in $wanted and $ext not-in $enabled { ^spicetify config extensions $ext o> /dev/null }
        if $ext not-in $wanted and $ext in $enabled { ^spicetify config extensions $"($ext)-" o> /dev/null }
    }
}

# The spicetify color scheme as a record of key to hex in the ini's order, null without a palette.
export def spicetify-palette []: nothing -> any {
    let p = palette-rgb "spotify theme"
    if $p == null { return null }
    let bg = $p.bg | condition-bg
    let fg = $p.fg | readable-on $bg --ratio 7.0
    let accent = $p.c4 | accent-app | readable-on $bg
    let muted = $p.c8 | readable-on $bg --ratio 1.9
    let card = $bg | shade 0.03
    let highlight = $bg | shade 0.075
    let highlight_elevated = $bg | shade $SHADE_CURRENT

    let colors = {
        text: $fg, subtext: ($fg | dim-toward $bg --ratio 4.6), main: $bg, main-elevated: ($bg | shade $SHADE_CHROME)
        highlight: $highlight, highlight-elevated: $highlight_elevated, sidebar: $bg, player: $bg, card: $card
        shadow: [0.0 0.0 0.0], selected-row: $fg, button: $accent, button-active: ($accent | lift 0.08)
        button-disabled: $muted, tab-active: $highlight_elevated, notification: ($accent | selection-pair $fg | first)
        notification-error: ($accent | semantic error $bg --ratio 3.0), misc: $muted
        card-background: $highlight, card-hover: $highlight, gradienttop: $card, gradientbottom: $bg
    } | items {|key, rgb| {$key: ($rgb | rgb-to-hex)} } | into record

    let bad = $colors | transpose key hex | where hex !~ '^[0-9A-Fa-f]{6}$'
    assert equal $bad [] "spicetify-palette: color.ini takes six hex digits"
    assert ($colors.text != $colors.main) $"spicetify-palette: the text has the background's color ($colors.main)"
    $colors
}

# user.css with the radius and the font
def user-css []: nothing -> string {
    let font = font-load
    let css = open --raw config/user.css
        | str replace --regex --multiline '^(\s*--radius:) .*$' $"${1} ($RADIUS_PX)px;"
        | str replace --regex --multiline '^(\s*--font-scale:) .*$' $"${1} ($font.scale);"
        | str replace --regex 'font-family: "[^"]*", "Symbols Nerd Font"' $'font-family: "($font.family)", "Symbols Nerd Font"'

    assert ($css | str contains $"--radius: ($RADIUS_PX)px;") "user-css: config/user.css has no --radius line to fill"
    assert ($css | str contains $"--font-scale: ($font.scale);") "user-css: config/user.css has no --font-scale line to fill"
    assert ($css | str contains $'font-family: "($font.family)",') "user-css: config/user.css has no font-family line to fill"
    $css
}

export def theme [cfg: record, wallpaper: string] {
    let ini = spicetify-dir | path join $THEME_INI
    let css = spicetify-dir | path join $THEME_CSS
    let colors = spicetify-palette

    if $colors == null or not ($ini | path dirname --num-levels 2 | path exists) { return [] }
    let width = $colors | columns | str length | math max
    let body = $colors | items {|key, hex| $"($key | fill --width $width) = ($hex)\n" } | str join
    assert (($body | lines | length) == ($colors | columns | length)) $"spotify theme: a color breaks its line: ($body)"
    assert ($ini != $css) $"spotify theme: the colors and the stylesheet share ($ini)"

    [
        (file-text $ini $"[pywal]\n($body)" --generated --then [./scripts/spotify-reload.nu])
        (file-text $css (user-css) --generated --then [./scripts/spotify-reload.nu])
    ]
}
