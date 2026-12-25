use module.nu *
use std/assert
use ../apps/mod.nu [ELECTRON_SECRET_STORE]
use ../spotify/mod.nu [spicetify-palette]
use ../../core/wallust/scripts/palette.nu [RADIUS_PX hex-rgb255 hex-to-rgb is-light rgb-to-hex semantic]
use ../../core/wallust/scripts/font.nu [font-load]
use ../../../platforms/homelab.nu [HOMELAB]

# Clients of the lab's media servers. navidrome is reached in Subsonic mode only: its native /api stays behind Authelia
export const meta = {deps: [core/wallust], owner_packages: {pacman: [feishin jellyfin-desktop supersonic-desktop]}}

# audiobookshelf has no linux client, its web app is the client
const BOOKS_URL = $"https://books.($HOMELAB.domain)"
# feishin's add-server form, filled in: subsonic, as only navidrome's /rest skips authelia (its /api does not)
const FEISHIN_ENV = {SERVER_NAME: Homelab, SERVER_TYPE: subsonic, SERVER_URL: $"https://music.($HOMELAB.domain)"}
# feishin watches this folder and reloads a changed json at once; built-in theme ids win over a file's, hence the name
const FEISHIN_THEMES = "feishin/Themes"
const FEISHIN_THEME = "wallust"
const FEISHIN_ROOT_FONT_PX = 16
const FEISHIN_RADII = [xs sm md lg xl]

def books-entry []: nothing -> string {
    let entry = [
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

    assert ($entry | str starts-with "[Desktop Entry]\n") "books-entry: the group header does not come first"
    assert ($BOOKS_URL !~ '[\s%]') $"books-entry: Exec reads a space or a percent sign its own way: ($BOOKS_URL)"
    $entry
}

def hex-alpha [percent: int]: string -> string {
    let channels = $in | hex-rgb255 | str join " "
    assert ($percent >= 0) $"hex-alpha: ($percent)% is no opacity"
    assert ($percent <= 100) $"hex-alpha: ($percent)% is no opacity"
    $"rgb\(($channels) / ($percent)%\)"
}

# Feishin's theme from spotify's palette, as Discord and Fluxer take it, so the media clients look alike; null without a palette.
def feishin-theme [stylesheet: string]: nothing -> any {
    let c = spicetify-palette
    if $c == null { return null }
    let hex = $c | items {|key, value| {$key: $"#($value)"} } | into record
    let bg = $c.main | hex-to-rgb
    let accent = $c.button | hex-to-rgb
    let radius = $"($RADIUS_PX)px"
    assert ($stylesheet ends-with .css) $"feishin-theme: ($stylesheet) is no stylesheet"
    assert ($stylesheet == ($stylesheet | path basename)) $"feishin-theme: feishin looks for ($stylesheet) beside the theme"

    {
        mode: (if ($bg | is-light) { "light" } else { "dark" })
        stylesheets: [$stylesheet]
        colors: {
            background: $hex.main, background-alternate: $hex.main-elevated
            surface: $hex.highlight, surface-foreground: $hex.text
            foreground: $hex.text, foreground-muted: $hex.subtext
            primary: $hex.button, state-info: $hex.button, state-error: $hex.notification-error
            state-warning: ($accent | semantic warn $bg --ratio 3.0 | rgb-to-hex --prefix "#")
            state-success: ($accent | semantic ok $bg --ratio 3.0 | rgb-to-hex --prefix "#")
        }
        app: {
            overlay-header: $"linear-gradient\(transparent 0%, ($c.main | hex-alpha 85) 100%\), var\(--theme-background-noise\)"
            overlay-subheader: ($"linear-gradient\(180deg, ($c.main | hex-alpha 5) 0%,"
                + " var(--theme-colors-background) 100%), var(--theme-background-noise)")
            scrollbar-handle-background: ($c.misc | hex-alpha 40)
            scrollbar-handle-hover-background: ($c.misc | hex-alpha 70)
            scrollbar-handle-active-background: ($c.misc | hex-alpha 90)
        }
        mantineOverride: {radius: ($FEISHIN_RADII | each {|size| {$size: $radius} } | into record), defaultRadius: $radius}
    }
}

def feishin-css []: nothing -> string {
    let font = font-load
    let size_px = $FEISHIN_ROOT_FONT_PX * $font.scale | math round
    assert ($size_px > 0) $"feishin-css: a font scale of ($font.scale) leaves no text"
    assert (not ($font.family | str contains '"')) $"feishin-css: a quote ends the font's name: ($font.family)"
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

    let decls = [
        (file-text ($dir | path join $stylesheet) $css --generated)
        (file-text ($dir | path join $"($FEISHIN_THEME).json") ($theme | to json) --generated)
    ]

    assert ($stylesheet =~ '-[0-9a-f]{8}\.css$') $"lab-media theme: feishin re-reads no stylesheet whose name keeps still: ($stylesheet)"
    assert (($theme.stylesheets | first) == $stylesheet) $"lab-media theme: the theme names another stylesheet: ($theme.stylesheets | to nuon)"
    $decls
}

export def link [cfg: record] {
    assert ($FEISHIN_ENV.SERVER_URL =~ '^https://[^/]+$') $"lab-media link: ($FEISHIN_ENV.SERVER_URL) is no https origin, feishin appends /rest"
    assert ($BOOKS_URL != $FEISHIN_ENV.SERVER_URL) $"lab-media link: books and music share ($BOOKS_URL)"
    if not (owner-unlocked) or not (platform-has homelab) { return [] }

    [
        (file-text (xdg data applications audiobookshelf.desktop) (books-entry))
        # feishin keeps the server password in electron's safe storage
        (desktop-exec feishin.desktop /usr/bin/feishin --args $ELECTRON_SECRET_STORE --env-vars $FEISHIN_ENV)
    ]
}
