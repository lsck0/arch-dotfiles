use module.nu *
use ini.nu [ini-apply ini-rows]
use ../../core/wallust/scripts/palette.nu [ICON_THEMES hex-rgb255 hex-to-rgb readable-on rgb-to-hex semantic shade]
use ../../core/wallust/scripts/font.nu [font-load]
use ../cursor/mod.nu [CURSOR_SIZE_PX STOCK cursor-name cursor-size]

# oomox: kde's portal answers org.freedesktop.appearance color-scheme on every notifyChange, and a running gtk4 app
# rereads its gtk.css import of oomox's export only when that scheme flips, so the export must land first
export const meta = {
    deps: [core/locale desktop/oomox]
    reads: [desktop/cursor desktop/hyprland]
    packages: {
        pacman: [
            ark bluedevil dolphin kdeplasma-addons kscreen plasma-desktop plasma-integration plasma-nm plasma-pa plasma-vault
            polkit-kde-agent spectacle
        ]
    }
}

export const options = {
    kwin_outputs: {
        type: bool?
        default: null
        doc: "Ship the committed kwin output layout; detected: on when a connected monitor's EDID is one it describes"
        label: "KWin output layout"
    }
    locale: {type: bool, default: true, doc: "Ship plasma-localerc with core/locale's language", label: "Plasma locale"}
}

const DIR = path self config
const APPLETSRC = "plasma-org.kde.plasma.desktop-appletsrc"
const TEMPLATES = [$APPLETSRC plasmarc kscreenlockerrc]
const OUTPUTS = "kwinoutputconfig.json"
const LOCALERC = "plasma-localerc"
const KDEGLOBALS = "kdeglobals"
const THEMED = [$KDEGLOBALS "color-schemes/pywal.colors"]
const CONFIG_DIRS = [KDE kdedefaults plasma-workspace]
const KICKOFF_FAVORITES = "favoritesPortedToKAstats=true"
const KICKOFF_FAVORITES_UNPORTED = "favoritesPortedToKAstats=false"
const DOLPHIN_VIEW = "dolphin/view_properties/global/.directory"
const DOLPHIN_DOCK = "dolphin/dock-state"
const WAL_WALLPAPER = "wal/wallpaper"
const SHELLRC = "plasmashellrc"
# the repo holds the stock cursor; the live copy names the one desktop/cursor puts in effect
const KCMINPUTRC = "kcminputrc"
# backup pins the touchpad's NaturalScroll to this: link renders desktop/hyprland's natural_scroll in, so machines do not flip the repo copy
const NATURAL_SCROLL_STOCK = true
const SHELL_UPDATES = "/usr/share/plasma/shells/org.kde.plasma.desktop/contents/updates"
const KCONF_UPDATERC = "kconf_updaterc"
# not *rc: rc-files would copy it whole
const KCONF_SEED = "kconf_update.seed"
# backup pins every Image= to this stock one: link renders the live wallpaper in, so the repo does not churn on theme switches
const WALLPAPER_STOCK = "alena-aenami-avalanches.jpg"
const WALLPAPER_SECTION = '^\[(?<s>Containments\]\[\d+\]\[Wallpaper\]\[org\.kde\.image\]\[General)\]$'
const DRM = "/sys/class/drm"
const MODERNCLOCK = {id: com.github.prayag2.modernclock, url: "https://github.com/prayag2/kde_modernclock", commit: 5c86f0f23d2646be7e9872fc5e769bdce259af92} # committed 2024-03-07
const KDE_FONT_KEYS = [
    [group key];
    [General font] [General fixed] [General menuFont] [General smallestReadableFont] [General toolBarFont] [WM activeFont]
]
const KDE_SMALLEST_OFFSET = 2
# Button, header and alternate-row surfaces stepped off the conditioned bg, as oomox steps its gtk ones.
const KDE_SURFACE_SHADES = {alt: 0.03, header: 0.045, button: 0.075}
const KDE_INACTIVE_RATIO = 3.0
# Runtime state KDE rewrites on its own; dropped from the backup so the repo does not churn on it.
const VOLATILE_KEYS = [
    [file section key];
    ["KDE/UserFeedback.conf" UserFeedback LastEncouragement]
    [kded6rc PlasmaBrowserIntegration shownCount]
    [plasmashellrc Updates performed]
]

def kcminput-cursor [name: string, size: int]: string -> string {
    str replace --regex '(?m)^cursorTheme=.*$' $"cursorTheme=($name)" | str replace --regex '(?m)^cursorSize=.*$' $"cursorSize=($size)"
}

# KWin's per-type libinput defaults, so mice and touchpads scroll as under Hyprland: its natural_scroll is touchpad-only.
def kcminput-scroll [natural: bool]: nothing -> record {
    {"Libinput][Defaults][Pointer": {NaturalScroll: false}, "Libinput][Defaults][Touchpad": {NaturalScroll: $natural}}
}

def rc-files []: nothing -> list<string> {
    glob ($DIR | path join "*rc") | path basename
    | where $it not-in ($TEMPLATES ++ $THEMED ++ [$LOCALERC])
}

export def detect [cfg: record]: nothing -> record {
    # outputs without an edidHash (a VM's) match no connected screen
    let ours = open ($DIR | path join $OUTPUTS) | where name == outputs | get --optional 0.data.edidHash | default []

    # the connectors are links, which glob does not follow
    let connected = ls $DRM | get name | each { path join edid } | where ($it | path exists) | each { open --raw $in | hash md5 }

    {kwin_outputs: ($connected | any { $in in $ours })}
}

def wallpaper-values [applets: string, wallpaper: string]: nothing -> record {
    let image = {Image: $"file://($wallpaper)"}
    $applets | lines | parse --regex $WALLPAPER_SECTION | get s | reduce --fold {} {|s, acc| $acc | insert $s $image }
}

# The wallpaper the last theme switch applied, "" before the first.
def wallpaper-current []: nothing -> string {
    let link = xdg cache $WAL_WALLPAPER
    if ($link | path exists) { $link | path expand } else { "" }
}

# An ini text's keys as ini-merge values, {section: {key: value}}.
def ini-values [text: string]: nothing -> record {
    ini-rows $text | where key != null
    | reduce --fold {} {|r, acc| $acc | upsert $r.section {|v| $v | get --optional $r.section | default {} | insert $r.key $r.value } }
}

# A repo ini's keys merged into dest only where dest lacks them.
def ini-seed [src: path, dest: path]: nothing -> record {
    ini-merge $dest (ini-values (open --raw $src)) --missing-only
}

# Every shell update script marked performed: the layout is already updated, else first login rewrites plasmashellrc.
def shell-updates-done []: nothing -> record {
    let scripts = glob ($SHELL_UPDATES | path join "*.js") | sort
    if ($scripts | is-empty) { {} } else { {Updates: {performed: ($scripts | str join ",")}} }
}

# The weather widget's place from secrets' state; blank without it, so the widget opens unset and asks for one.
def weather-values []: nothing -> record {
    let weather = secret-path state plasma weather.nuon
    let place = if (owner-unlocked) and ($weather | path exists) { open $weather } else { {display: "", info: ""} }

    {WEATHER_PLACE: $place.display, WEATHER_INFO: $place.info}
}

export def link [cfg: record] {
    let values = {HOME: $nu.home-dir, DOTFILES: $env.DOTFILES}
    let applet_values = $values | merge (weather-values)

    # kickoff ports its favorites into the activity database only while this is false; a fresh account has none yet
    let fresh = not (xdg data kactivitymanagerd resources database | path exists)
    # rendered in too, else every apply would take back what theme set
    let wallpaper = wallpaper-current
    let lang = $cfg.deps?."core/locale"?.lang?

    let applets = file-render (host-seed $DIR $APPLETSRC) (xdg config $APPLETSRC) $applet_values
        | update content { if $fresh { str replace $KICKOFF_FAVORITES $KICKOFF_FAVORITES_UNPORTED } else { $in } }
        | update content {|d| if $wallpaper == "" { $d.content } else { $d.content | ini-apply (wallpaper-values $d.content $wallpaper) false } }

    let dirs = $CONFIG_DIRS | each {|d| glob ($DIR | path join $d "**/*") --no-dir } | flatten
        | each {|f| file-copy $f (xdg config ($f | path relative-to $DIR)) }

    [
        (files-into (xdg data applications) ...(glob ($DIR | path join applications "*.desktop")))
        # only seeded: dolphin rewrites its view properties on every view change
        (ini-seed ($DIR | path join $DOLPHIN_VIEW) (xdg data $DOLPHIN_VIEW))
        # only seeded: dolphin rewrites its dock sizes on close; kiosk hides it only via shell_access=false (no exec)
        (ini-merge (xdg state dolphinstaterc) {State: {State: (open --raw ($DIR | path join $DOLPHIN_DOCK) | str trim)}} --missing-only)
        (rc-files | where $it not-in [$SHELLRC $KCMINPUTRC] | each {|f| file-copy ($DIR | path join $f) (xdg config $f) })
        (file-text (xdg config $KCMINPUTRC) (open --raw ($DIR | path join $KCMINPUTRC) | kcminput-cursor (cursor-name ($cfg.deps?."desktop/cursor"?.active? | default false)) (cursor-size $cfg.deps?."desktop/cursor"?) | ini-apply (kcminput-scroll ($cfg.deps?."desktop/hyprland"?.natural_scroll? | default false)) false))
        (file-text (xdg config $SHELLRC) (open --raw ($DIR | path join $SHELLRC) | ini-apply (shell-updates-done) true))
        # kconf_update's done record: rerunning plasma6.0-remove-old-shortcuts would drop shortcuts the repo keeps
        (ini-seed ($DIR | path join $KCONF_SEED) (xdg config $KCONF_UPDATERC))
        (if $cfg.locale and $lang != null { file-render ($DIR | path join $LOCALERC) (xdg config $LOCALERC) {LANG: $lang} })
        $applets
        ($TEMPLATES | where $it != $APPLETSRC | each {|f| file-render ($DIR | path join $f) (xdg config $f) $values })
        (if $cfg.kwin_outputs == true { file-copy ($DIR | path join $OUTPUTS) (xdg config $OUTPUTS) })
        $dirs
        (modernclock)
    ]
}

# The checkout is fetched only while the applet is missing: once installed it is no longer read.
def modernclock []: nothing -> list<record> {
    let installed = xdg data plasma plasmoids $MODERNCLOCK.id
    let src = xdg cache dotfiles modernclock
    let package = $src | path join package
    let fetch = if ($installed | path exists) { [] } else { fetch-git $MODERNCLOCK.url $MODERNCLOCK.commit $src }

    $fetch | append (exec $"install ($MODERNCLOCK.id)" [kpackagetool6 -t Plasma/Applet -i $package] --creates $installed --requires $package)
}

# c6/c5 links nearly vanish on the selection accent, so readable-on walks them toward black or white.
def selection [p: record]: nothing -> list<string> {
    let accent = $p.c4 | hex-to-rgb
    [$p.bg $p.c6 $p.c5] | each { hex-to-rgb | readable-on $accent | rgb-to-hex --prefix "#" }
}

def kde-colors [p: record]: nothing -> record {
    let kde_from_hex = {|hex| $hex | hex-rgb255 | str join "," }

    let accent = do $kde_from_hex $p.c4
    let sel = selection $p | each { do $kde_from_hex $in }
    let kde_from_rgb = {|color| do $kde_from_hex ($color | rgb-to-hex) }
    let sel_inactive = do $kde_from_rgb ($p.fg | hex-to-rgb | readable-on ($p.c4 | hex-to-rgb) --ratio $KDE_INACTIVE_RATIO)

    let bg = $p.bg_conditioned | hex-to-rgb
    let surface = $KDE_SURFACE_SHADES | update cells {|amount| $bg | shade $amount } | insert base $bg

    let text = {|on|
        # semantic's hue walk is bounded, so readable-on holds the status colors to the text ratio
        let status = {|role| do $kde_from_rgb ($p.c4 | hex-to-rgb | semantic $role $on | readable-on $on) }
        {
            fg: (do $kde_from_rgb ($p.fg | hex-to-rgb | readable-on $on))
            inactive: (do $kde_from_rgb ($p.c8 | hex-to-rgb | readable-on $on --ratio $KDE_INACTIVE_RATIO))
            link: (do $kde_from_rgb ($p.c6 | hex-to-rgb | readable-on $on))
            visited: (do $kde_from_rgb ($p.c5 | hex-to-rgb | readable-on $on))
            negative: (do $status error)
            neutral: (do $status warn)
            positive: (do $status ok)
        }
    }

    let set = {|bg, alt, fg, active, t|
        {
            BackgroundNormal: $bg BackgroundAlternate: $alt ForegroundNormal: $fg ForegroundInactive: $t.inactive
            ForegroundActive: $active DecorationFocus: $accent DecorationHover: $accent ForegroundLink: $t.link
            ForegroundVisited: $t.visited ForegroundNegative: $t.negative ForegroundNeutral: $t.neutral
            ForegroundPositive: $t.positive
        }
    }

    let on = {|bg, alt, title|
        let t = do $text $bg
        do $set (do $kde_from_rgb $bg) (do $kde_from_rgb $alt) ($t | get $title) $accent $t
    }

    let sel_text = do $text ($p.c4 | hex-to-rgb) | merge {inactive: $sel_inactive, link: $sel.1, visited: $sel.2}
    let plain = do $on $surface.base $surface.alt fg
    let title = do $text $surface.base
    let title_inactive = do $text $surface.alt

    {
        "Colors:Window": $plain
        "Colors:View": $plain
        "Colors:Button": (do $on $surface.button $surface.alt fg)
        "Colors:Tooltip": $plain
        "Colors:Header": (do $on $surface.header $surface.base fg)
        "Colors:Header][Inactive": (do $on $surface.header $surface.base inactive)
        "Colors:Complementary": $plain
        "Colors:Selection": (do $set $accent $accent $sel.0 $sel.0 $sel_text)
        WM: {
            activeBackground: (do $kde_from_rgb $surface.base) activeBlend: (do $kde_from_rgb $surface.base) activeForeground: $title.fg
            inactiveBackground: (do $kde_from_rgb $surface.alt) inactiveBlend: (do $kde_from_rgb $surface.alt) inactiveForeground: $title_inactive.inactive
        }
        General: {ColorScheme: pywal, AccentColor: $accent}
    }
}

# A running plasmashell keeps its wallpaper until told.
export def wallpaper-apply [wallpaper: string]: nothing -> nothing {
    if not (process-running plasmashell) { return }
    ^plasma-apply-wallpaperimage $wallpaper
}

# Running KDE apps (dolphin's daemon) keep their palette until told, and widgets built later inherit it.
export def palette-notify []: nothing -> nothing {
    if ($env.DBUS_SESSION_BUS_ADDRESS? | is-empty) { return }
    ^dbus-send --session --type=signal /KGlobalSettings org.kde.KGlobalSettings.notifyChange int32:0 int32:0
}

def wallpaper-set [wallpaper: string]: nothing -> list<record> {
    let applets = xdg config $APPLETSRC
    if $wallpaper == "" or not ($applets | path exists) { return [] }

    [(ini-merge $applets (wallpaper-values (open --raw $applets) $wallpaper) --then (then-step wallpaper-apply $wallpaper))]
}

# The qt font strings' family and size over the template's: the font beside the palette (core/wallust/scripts/font.nu).
def kde-fonts [template: string]: nothing -> record {
    let font = font-load
    let size = $font.ui_size
    let current = $template | lines

    $KDE_FONT_KEYS | reduce --fold {} {|k, acc|
        let line = $current | where ($it | str starts-with $"($k.key)=") | get --optional 0
        if $line == null { return $acc }

        let fields = $line | str replace $"($k.key)=" "" | split row ","
        let pt = if $k.key == smallestReadableFont { $size - $KDE_SMALLEST_OFFSET } else { $size }
        let family = if $k.key == fixed { $font.mono } else { $font.family }

        $acc | upsert $k.group {|r| $r | get --optional $k.group | default {} | insert $k.key ($fields | update 0 $family | update 1 ($pt | into string) | str join ",") }
    }
}

export def theme [cfg: record, wallpaper: string] {
    let p = palette-load
    let colors = if $p == null { null } else { kde-colors $p }

    let themed = $THEMED | each {|f|
        let dest = if $f == $KDEGLOBALS { xdg config $f } else { xdg data $f }
        if $colors == null { return (file-copy ($DIR | path join $f) $dest) }

        let colors = if $f == $KDEGLOBALS {
            let icons = if $p.light == "1" { $ICON_THEMES.light } else { $ICON_THEMES.dark }
            $colors | merge deep (kde-fonts (open --raw ($DIR | path join $f))) | merge deep {Icons: {Theme: $icons}}
        } else {
            $colors | upsert General.Name pywal
        }

        file-text $dest (open --raw ($DIR | path join $f) | ini-apply $colors false) --generated --then (then-step palette-notify)
    }

    $themed ++ (wallpaper-set $wallpaper)
}

def themed-keys []: nothing -> list<string> {
    let grey = [bg fg c4 c5 c6 c8 bg_conditioned] | reduce --fold {} {|slot, acc| $acc | insert $slot "#808080" }
    let colors = kde-colors $grey | items {|section, keys| $keys | columns | each {|k| $"($section)/($k)" } } | flatten

    $colors ++ ($KDE_FONT_KEYS | each { $"($in.group)/($in.key)" }) ++ ["General/ColorSchemeHash" "Icons/Theme"]
}

# Themed keys as the module has them, so only a real settings edit reaches the backup.
def kdeglobals-back [live: string, template: string]: nothing -> string {
    let themed = themed-keys
    let own = {|r| $r.key != null and $"($r.section)/($r.key)" in $themed }
    let kept = ini-rows $template | where {|r| do $own $r }

    ini-rows $live | each {|r|
        if not (do $own $r) { return $r.line }
        $kept | where section == $r.section and key == $r.key | get --optional 0.line
    } | compact | to text
}

def strip-volatile []: nothing -> nothing {
    for v in $VOLATILE_KEYS {
        let dest = $DIR | path join $v.file
        if not ($dest | path exists) { continue }

        ini-rows (open --raw $dest) | where {|r| not ($r.section == $v.section and $r.key == $v.key) }
        | get line | to text | save --force $dest
    }
}

# The seed as every machine's done migrations, sorted: a plain copy of per-machine file times flips on every sync.
def kconf-back [live: path, seed: path]: nothing -> nothing {
    let have = ini-values (open --raw $seed)
    let now = ini-values (open --raw $live)
    let sections = $have | columns | append ($now | columns) | uniq | sort

    $sections | each {|section|
        let keys = $have | get --optional $section | default {} | merge ($now | get --optional $section | default {})
            | reject --optional ctime mtime

        let keys = if "done" in ($keys | columns) {
            let done = [$have $now] | each { get --optional $section | get --optional done | default "" | split row "," }
                | flatten | where $it != "" | uniq | sort
            $keys | update done ($done | str join ",")
        } else { $keys }

        let header = if $section == "" { [] } else { [$"[($section)]"] }
        $header ++ ($keys | items {|k, v| $"($k)=($v)" } | sort)
    } | each { str join "\n" } | str join "\n\n" | $"($in)\n" | save --force $seed
}

export def backup [cfg: record]: nothing -> nothing {
    let files = rc-files | append (if $cfg.kwin_outputs == true { [$OUTPUTS] } else { [] })

    for f in $files {
        if (xdg config $f | path exists) { cp --force (xdg config $f) ($DIR | path join $f) }
    }

    let kcminput = $DIR | path join $KCMINPUTRC
    open --raw $kcminput | kcminput-cursor $STOCK $CURSOR_SIZE_PX | ini-apply (kcminput-scroll $NATURAL_SCROLL_STOCK) false | save --force $kcminput

    if (xdg config $KCONF_UPDATERC | path exists) { kconf-back (xdg config $KCONF_UPDATERC) ($DIR | path join $KCONF_SEED) }

    let globals = xdg config $KDEGLOBALS
    if ($globals | path exists) {
        kdeglobals-back (open --raw $globals) (open --raw ($DIR | path join $KDEGLOBALS)) | save --force ($DIR | path join $KDEGLOBALS)
    }

    for f in $TEMPLATES {
        if not (xdg config $f | path exists) { continue }

        let dest = if $f == $APPLETSRC { host-file $DIR $f } else { $DIR | path join $f }
        mkdir ($dest | path dirname)

        open --raw (xdg config $f) | str replace --all $env.DOTFILES "@DOTFILES@" | str replace --all $nu.home-dir "@HOME@"
        | str replace --all --regex '(?m)^placeDisplayName=.*$' "placeDisplayName=@WEATHER_PLACE@"
        | str replace --all --regex '(?m)^placeInfo=.*$' "placeInfo=@WEATHER_INFO@"
        | str replace --all --regex '(?m)^Image=file://.*$' $"Image=file://@DOTFILES@/wallpapers/($WALLPAPER_STOCK)"
        | str replace $KICKOFF_FAVORITES_UNPORTED $KICKOFF_FAVORITES | save --force $dest
    }

    for d in $CONFIG_DIRS {
        if not (xdg config $d | path exists) { continue }

        # copied beside, then swapped in: a failed cp leaves the last good copy, not none
        let next = $DIR | path join $"($d).new"
        rm --recursive --force $next
        cp --recursive (xdg config $d) $next

        rm --recursive --force ($DIR | path join $d)
        mv $next ($DIR | path join $d)
    }

    strip-volatile
}
