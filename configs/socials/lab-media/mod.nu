use module.nu *
use ../apps/mod.nu [ELECTRON_SECRET_STORE]
use ../../core/wallust/scripts/palette.nu [RADIUS_PX SHADE_CHROME SHADE_HOVER accent-app condition-bg dim-toward hex-rgb255 is-light palette-rgb readable-on rgb-to-hex semantic shade]
use ../../core/wallust/scripts/font.nu [font-load]

# Clients of the lab's media servers. navidrome is reached in Subsonic mode only: its native /api stays behind Authelia
export const meta = {deps: [core/wallust], owner_packages: {pacman: [feishin jellyfin-desktop supersonic-desktop]}}

# audiobookshelf has no linux client, its web app is the client
const BOOKS_URL = "https://books.lsck0.dev"
# feishin's add-server form, filled in: subsonic, as only navidrome's /rest skips authelia (its /api does not)
const FEISHIN_SERVER = {SERVER_NAME: Homelab, SERVER_TYPE: subsonic, SERVER_URL: "https://music.lsck0.dev"}
# feishin watches this folder and reloads a changed json at once; built-in theme ids win over a file's, hence the name
const FEISHIN_THEMES = "feishin/Themes"
const FEISHIN_THEME = "wallust"
# feishin sizes everything in rem; its own 16 reads oversized beside the rest of the desktop
const FEISHIN_ROOT_FONT_PX = 13
const FEISHIN_RADII = [xs sm md lg xl]

def books-entry []: nothing -> string {
    [
        "[Desktop Entry]"
        "Type=Application"
        "Name=Audiobookshelf"
        "Comment=Ebooks and audiobooks from the homelab"
        "TryExec=xdg-open"
        $"Exec=xdg-open ($BOOKS_URL)"
        "Icon=audio-x-generic"
        "Terminal=false"
        "Categories=AudioVideo;Audio;Office;"
    ] | to text
}

def hex [] { rgb-to-hex --prefix "#" }

def rgb-alpha [percent: int]: list<float> -> string {
    let channels = $in | rgb-to-hex | hex-rgb255 | str join " "
    $"rgb\(($channels) / ($percent)%\)"
}

def feishin-theme [stylesheet: string]: nothing -> any {
    let p = palette-rgb "feishin theme"
    if $p == null { return null }
    let bg = $p.bg | condition-bg
    let fg = $p.fg | readable-on $bg --ratio 7.0
    let accent = $p.c4 | accent-app | readable-on $bg --ratio 3.0
    let muted = $p.c8 | readable-on $bg --ratio 1.9
    let radius = $"($RADIUS_PX)px"

    {
        mode: (if ($bg | is-light) { "light" } else { "dark" })
        stylesheets: [$stylesheet]
        colors: {
            background: ($bg | hex), background-alternate: ($bg | shade $SHADE_CHROME | hex)
            surface: ($bg | shade $SHADE_HOVER | hex), surface-foreground: ($fg | hex)
            foreground: ($fg | hex), foreground-muted: ($fg | dim-toward $bg --ratio 4.6 | hex)
            primary: ($accent | hex), state-info: ($accent | hex)
            state-error: ($accent | semantic error $bg --ratio 3.0 | hex)
            state-warning: ($accent | semantic warn $bg --ratio 3.0 | hex)
            state-success: ($accent | semantic ok $bg --ratio 3.0 | hex)
        }
        app: {
            overlay-header: $"linear-gradient\(transparent 0%, ($bg | rgb-alpha 85) 100%\), var\(--theme-background-noise\)"
            overlay-subheader: $"linear-gradient\(180deg, ($bg | rgb-alpha 5) 0%, var\(--theme-colors-background\) 100%\), var\(--theme-background-noise\)"
            scrollbar-handle-background: ($muted | rgb-alpha 40)
            scrollbar-handle-hover-background: ($muted | rgb-alpha 70)
            scrollbar-handle-active-background: ($muted | rgb-alpha 90)
        }
        mantineOverride: {radius: ($FEISHIN_RADII | each {|size| {$size: $radius} } | into record), defaultRadius: $radius}
    }
}

def feishin-css []: nothing -> string {
    let font = font-load
    let size_px = $FEISHIN_ROOT_FONT_PX * $font.scale | math round
    [
        ":root {"
        $"    --theme-content-font-family: \"($font.family)\", \"Symbols Nerd Font\", sans-serif !important;"
        $"    --theme-root-font-size: ($size_px)px !important;"
        "}"
    ] | to text
}

export def theme [cfg: record, wallpaper: string] {
    if (which feishin | is-empty) { return [] }
    # feishin re-reads a stylesheet only when its json changes, so the stylesheet's name carries its content's hash
    let css = feishin-css
    let stylesheet = $"($FEISHIN_THEME)-($css | hash sha256 | str substring 0..<8).css"
    let theme = feishin-theme $stylesheet
    if $theme == null { return [] }
    let dir = xdg config $FEISHIN_THEMES

    [
        (file-text ($dir | path join $stylesheet) $css --generated)
        (file-text ($dir | path join $"($FEISHIN_THEME).json") ($theme | to json) --generated)
    ]
}

export def link [cfg: record] {
    if not (owner-unlocked) or not (platform-has homelab) { return [] }

    [
        (file-text (xdg data applications audiobookshelf.desktop) (books-entry))
        # feishin keeps the server password in electron's safe storage
        (desktop-exec feishin.desktop /usr/bin/feishin --args $ELECTRON_SECRET_STORE --env-vars $FEISHIN_SERVER)
    ]
}
