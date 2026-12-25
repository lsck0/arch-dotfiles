use module.nu *
use std/assert
use secrets.nu [owner-system-unlocked]
use ../../core/wallust/scripts/palette.nu [
    ACCENT2_RATIO EDGE_ALPHA OPACITY_SHELL OPACITY_SHELL_LIGHT RADIUS_PX SHADE_CHROME TEXT_RATIO WHITE
    hex-to-rgb is-light mix opacity-boost opacity-lift passes quantize readable-on rgb-to-hex shade wal-colors-file
]
use ../../core/wallust/scripts/font.nu [font-load]
use ../../base/xdg/mod.nu [search-engine]

export const meta = {
    deps: [desktop/qutebrowser]
    # base/xdg: its search_url is the policy's default engine
    reads: [desktop/hyprland base/xdg]
    packages: {pacman: [espeak-ng firefox plasma-browser-integration python-pywalfox speech-dispatcher]}
    inputs: [
        "~/.config/mozilla/firefox/profiles.ini"
        "~/.local/share/torbrowser/tbb/x86_64/tor-browser/Browser/TorBrowser/Data/Browser/profiles.ini"
    ]
}

# config/policies.json's force_installed ids, the extensions_off picks (firefox.test.nu holds the two equal)
export const FORCED_EXTENSIONS = [
    "78272b6fa58f4a1abaac99321d503a20@proton.me"
    "deArrow@ajay.app"
    "foxytab@eros.man"
    "jid1-MnnxcxisBPnSXQ@jetpack"
    "jobcentertycoon@gmail.com"
    "plasma-browser-integration@kde.org"
    "pywalfox@frewacom.org"
    "seventv-next@7tv.app"
    "sponsorBlocker@ajay.app"
    "uBlock0@raymondhill.net"
    "{74145f27-f039-47ce-a470-a662b129930a}"
    "{762f9885-5a13-4abd-9c77-433dcd38b8fd}"
    "{88ebde3a-4581-4c6b-8019-2a05a9e3e938}"
]

# what the settings window shows for each forced id
const EXTENSION_NAMES = {
    "78272b6fa58f4a1abaac99321d503a20@proton.me": "Proton Pass"
    "deArrow@ajay.app": "DeArrow"
    "foxytab@eros.man": "FoxyTab"
    "jid1-MnnxcxisBPnSXQ@jetpack": "Privacy Badger"
    "jobcentertycoon@gmail.com": "Cookie Auto Decline"
    "plasma-browser-integration@kde.org": "Plasma Integration"
    "pywalfox@frewacom.org": "Pywalfox"
    "seventv-next@7tv.app": "7TV"
    "sponsorBlocker@ajay.app": "SponsorBlock"
    "uBlock0@raymondhill.net": "uBlock Origin"
    "{74145f27-f039-47ce-a470-a662b129930a}": "ClearURLs"
    "{762f9885-5a13-4abd-9c77-433dcd38b8fd}": "Return YouTube Dislike"
    "{88ebde3a-4581-4c6b-8019-2a05a9e3e938}": "Hide YouTube Shorts"
}

export const options = {
    extensions_off: {
        type: list<string>
        default: []
        doc: ("Force-installed extensions to leave out by id: blocked, so firefox removes one already installed; the rest "
            + "stay installed and unremovable, one deleted from the profile comes back on the next start")
        label: "Extensions left out"
        choices: $FORCED_EXTENSIONS
        choice_labels: $EXTENSION_NAMES
    }
    save_logins: {
        type: bool
        default: false
        doc: "Firefox offers to save passwords; off for a separate password manager"
        label: "Offer to save logins"
    }
    safe_browsing: {type: bool, default: false, doc: "Google Safe Browsing warnings for phishing, malware and downloads", label: "Safe Browsing"}
}

const HOME_DIR = ".config/mozilla/firefox"
# the in-content accent against the page background, as for any control
const CONTENT_ACCENT_RATIO = 3.0
# torbrowser-launcher's install; the same firefox, themed by the same userChrome.css
const TOR_INI = ".local/share/torbrowser/tbb/x86_64/tor-browser/Browser/TorBrowser/Data/Browser/profiles.ini"
const FIREFOX_DIR = "/usr/lib/firefox"
const POLICIES = "/etc/firefox/policies/policies.json"
# a secrets module's config/firefox-policies.json (work sso sites); found by name, so the public tree names no module
const SECRETS_DIR = path self ../../secrets
const NATIVE_HOSTS = ".mozilla/native-messaging-hosts"
const PLASMA_HOST_BIN = "/usr/bin/plasma-browser-integration-host"
# thunderbird's headless run is ended on purpose, firefox's only when it hangs; profiles.ini is their result
const HEADLESS_TIMEOUT = "20"
# the policy's query placeholder, chromium's too
export const SEARCH_TERMS = "{searchTerms}"
const SAFE_BROWSING_PREFS = [
    browser.safebrowsing.malware.enabled browser.safebrowsing.phishing.enabled browser.safebrowsing.downloads.remote.enabled
]

# The profile dirs a firefox or thunderbird profiles.ini lists; none before the app's first start.
export def mozilla-profiles [ini: path]: nothing -> list<path> {
    assert equal ($ini | path basename) profiles.ini $"mozilla-profiles: ($ini) lists no profiles"
    if not ($ini | path exists) { return [] }
    open --raw $ini | lines | parse "Path={path}" | get path | each {|p| $ini | path dirname | path join $p } | where ($it | path exists)
}

def tor-profiles []: nothing -> list<path> {
    mozilla-profiles ($nu.home-dir | path join $TOR_INI)
}

def chrome-style [boost: float]: nothing -> string {
    # opacity-lift caps the top, a negative boost would go under the contrast floor
    assert ($boost >= 0.0) $"chrome-style: a boost of ($boost)"
    assert ($OPACITY_SHELL_LIGHT >= $OPACITY_SHELL) "chrome-style: the light shell's floor is under the dark one's"
    let percent = {|opacity| $"($opacity * 100 | math round)%" }
    [
        ":root {"
        $"    --rtk-radius: ($RADIUS_PX)px;"
        $"    --rtk-edge-alpha: (do $percent $EDGE_ALPHA);"
        $"    --appshell-opacity: (do $percent (opacity-lift $OPACITY_SHELL_LIGHT $boost));"
        "}"
        "@media (prefers-color-scheme: dark) {"
        "    :root {"
        $"        --appshell-opacity: (do $percent (opacity-lift $OPACITY_SHELL $boost));"
        "    }"
        "}"
    ] | to text
}

# A native messaging host: the script rendered into the data dir and the user manifest firefox finds it by.
def native-host [manifest: record, script: path, values: record]: nothing -> list<record> {
    # firefox takes no other host name, and drops the manifest without a word
    assert ($manifest.name =~ '^\w+(\.\w+)*$') $"native-host: ($manifest.name) is no host name to firefox"
    assert ($manifest.allowed_extensions | all { $in in $FORCED_EXTENSIONS }) $"native-host ($manifest.name): no such extension installed"
    let text = open --raw $script
    let unused = $values | columns | where {|name| $text !~ $"@($name)@" }
    assert equal $unused [] $"native-host ($manifest.name): ($script) takes no such value"
    assert ($text | str starts-with "#!") $"native-host ($manifest.name): ($script) names no interpreter"

    let host = xdg data dotfiles ($script | path parse | get stem)
    let manifest = $manifest | insert path $host | insert type stdio

    [
        (file-render $script $host $values --mode 755)
        (file-text ($nu.home-dir | path join $NATIVE_HOSTS $"($manifest.name).json") $"($manifest | to json --indent 2)\n")
    ]
}

# pywalfox install's manifest, pointed at pywalfox-host.sh instead of the package's main.sh
def pywalfox-host []: nothing -> list<record> {
    let main = glob /usr/lib/python3*/site-packages/pywalfox/bin/main.sh | sort | last
    if $main == null { return [] }

    let manifest = {
        name: pywalfox, description: "Automatically theme your browser using the colors generated by Pywal"
        allowed_extensions: [pywalfox@frewacom.org]
    }

    native-host $manifest scripts/pywalfox-host.sh {MAIN: $main, CACHE: (xdg cache wal pywalfox)}
}

# the package's manifest, shadowed by a user one pointed at plasma-host.sh
def plasma-host []: nothing -> list<record> {
    if not ($PLASMA_HOST_BIN | path exists) { return [] }

    let manifest = {
        name: org.kde.plasma.browser_integration, description: "Native connector for KDE Plasma"
        allowed_extensions: [plasma-browser-integration@kde.org]
    }

    native-host $manifest scripts/plasma-host.sh {HOST: $PLASMA_HOST_BIN}
}

export def link [cfg: record] {
    # an absolute one would replace the home it is joined to; the inputs name both files a second time
    assert (not ($HOME_DIR | str starts-with "/")) $"firefox: ($HOME_DIR) is not relative to the home"
    assert ($"~/($HOME_DIR)/profiles.ini" in $meta.inputs) "firefox: a new profile would not re-plan the module"
    assert ($"~/($TOR_INI)" in $meta.inputs) "firefox: a new tor browser profile would not re-plan the module"
    let chrome_css = open --raw config/userChrome.css
    assert ($chrome_css !~ "dotfiles-colors") "firefox: pywalfox's colours come from tor browser's stand-in"
    assert (open --raw config/user-tor.js | $in !~ '@[A-Z_]+@') "firefox: user-tor.js is copied, its placeholders stay"
    let root = $nu.home-dir | path join $HOME_DIR
    let ini = $root | path join profiles.ini

    if not ($ini | path exists) {
        # the hosts' headless guards go first: the run starts the force-installed extensions' native hosts
        return [(pywalfox-host) (plasma-host) (step profile-create)]
    }

    [
        # pywalfox looks in ~/.config/firefox
        (file-link $root (xdg config firefox))
        (mozilla-profiles $ini | each {|dir|
            [
                (file-copy config/userChrome.css ($dir | path join chrome userChrome.css))
                (file-render config/user.js ($dir | path join user.js) {HOME: $nu.home-dir})
            ]
        })
        (tor-profiles | each {|dir|
            # no pywalfox in tor browser (an extension marks its users): dotfiles-colors.css stands in for its theme
            let chrome = "@import url('dotfiles-colors.css');\n" + $chrome_css
            [
                (file-text ($dir | path join chrome userChrome.css) $chrome)
                (file-copy config/user-tor.js ($dir | path join user.js))
            ]
        })
        (pywalfox-host)
        (plasma-host)
        (if (which speech-dispatcher | is-not-empty) {
            [
                (unit-enable speech-dispatcher.socket --now)
                (file-text (xdg config speech-dispatcher speechd.conf)
                    "AddModule \"espeak-ng\" \"sd_espeak-ng\" \"espeak-ng.conf\"\nDefaultModule espeak-ng\n")
                (dropin speech-dispatcher.service services/speech-dispatcher-timeout.conf)
            ]
        })
        (user-hook firefox-profiles scripts/profile-link.nu --watch [$"%h/($HOME_DIR)/profiles.ini"])
    ]
}

# Runs a mozilla app headless once, so it writes its first profile and ini.
export def mozilla-profile-create [app: string, ini: path, ...args: string] {
    assert ($app in [firefox thunderbird]) $"mozilla-profile-create: ($app) has no profiles.ini"
    assert ($ini | str contains $app) $"mozilla-profile-create: ($ini) is not ($app)'s"
    # firefox's force-installed plasma extension starts its native host, a Qt app that aborts without a display
    let run = with-env {QT_QPA_PLATFORM: offscreen} { ^timeout $HEADLESS_TIMEOUT $app --headless ...$args | complete }

    if not ($ini | path exists) {
        error make {msg: $"($app) --headless wrote no profile: ($run.stderr | str trim | lines | last 3 | str join ' ')"}
    }
}

export def profile-create [] {
    # a screenshot run quits by itself: ended by the timeout's TERM, firefox records a crash and opens its first real
    # start on about:sessionrestore
    mozilla-profile-create firefox ($nu.home-dir | path join $HOME_DIR profiles.ini) "--screenshot" /dev/null about:blank
}

# The chrome's font, imported by userChrome.css; firefox and thunderbird read it at their next start.
export def mozilla-chrome-font []: nothing -> string {
    let font = font-load
    assert ($font.family !~ '["\\\n]') $"mozilla-chrome-font: ($font.family) ends the css string early"
    assert ($font.ui_size > 0) $"mozilla-chrome-font: a size of ($font.ui_size)pt"
    [
        ":root {"
        $"    --rtk-chrome-font: \"($font.family)\", \"JetBrainsMono Nerd Font\", monospace, sans-serif;"
        $"    --rtk-chrome-font-size: ($font.ui_size)pt;"
        "}"
    ] | to text
}

# pywalfox brightens fixed slots into its surfaces, so the slots are solved backwards until each surface holds contrast
export const PYWALFOX_POPUP = 1.25
export const PYWALFOX_FIELD = 1.85
export const PYWALFOX_FRAME_LIGHT = [0.1 205 220]
const PYWALFOX_SCALE_STEP = 0.95
const PYWALFOX_SCALE_COUNT_MAX = 60

# pywalfox's brighten: each channel v + v * f, clamped to lo..hi out of 255.
export def pywalfox-brighten [f: float, lo: int = 0, hi: int = 255]: list<float> -> list<float> {
    let rgb = $in
    assert equal ($rgb | length) 3 "pywalfox-brighten: not an rgb colour"
    assert ($lo <= $hi) $"pywalfox-brighten: an empty range ($lo)..($hi)"
    $rgb | each {|v| ([($v * 255 * (1 + $f)) $lo] | math max | [$in $hi] | math min | math round) / 255 }
}

# The slots pywalfox reads, as hex, from a palette's background, foreground and two accents.
export def pywalfox-slots [bg: string, fg: string, accent: string, accent2: string]: nothing -> record {
    let bg = $bg | hex-to-rgb
    let fg = $fg | hex-to-rgb
    let white = [1.0 1.0 1.0]

    let slots = if ($bg | is-light) {
        # the frame is the darker of the text's two grounds, white the other
        let frame = $bg | pywalfox-brighten $PYWALFOX_FRAME_LIGHT.0 $PYWALFOX_FRAME_LIGHT.1 $PYWALFOX_FRAME_LIGHT.2
        let text = $fg | readable-on $frame
        # color0 x2.25 is the text; color0 itself, darker still, is the focused text
        let c0 = $text | each { $in / (1 + $PYWALFOX_POPUP) }

        {
            color0: ($c0 | rgb-to-hex --prefix "#"), color7: ($bg | rgb-to-hex --prefix "#")
            color3: ($accent | hex-to-rgb | readable-on $white --ratio $ACCENT2_RATIO | rgb-to-hex --prefix "#")
            color5: ($accent2 | hex-to-rgb | readable-on $white --ratio $ACCENT2_RATIO | rgb-to-hex --prefix "#")
        }
    } else {
        # darkened until the url bar, the brightest surface, still carries the text
        mut frame = $bg | quantize

        for _ in 1..$PYWALFOX_SCALE_COUNT_MAX {
            if (passes $fg ($frame | pywalfox-brighten $PYWALFOX_FIELD) $TEXT_RATIO) { break }
            $frame = $frame | each { $in * $PYWALFOX_SCALE_STEP } | quantize
        }

        let field = $frame | pywalfox-brighten $PYWALFOX_FIELD

        {
            color0: ($frame | rgb-to-hex --prefix "#"), color15: ($fg | readable-on $field | rgb-to-hex --prefix "#")
            color10: ($accent | hex-to-rgb | readable-on $frame --ratio $ACCENT2_RATIO | rgb-to-hex --prefix "#")
            color13: ($accent2 | hex-to-rgb | readable-on $frame --ratio $ACCENT2_RATIO | rgb-to-hex --prefix "#")
        }
    }

    assert ("color0" in $slots) "pywalfox-slots: both of pywalfox's templates derive from color0"
    assert ($slots | columns | all { $in =~ '^color(\d|1[0-5])$' }) $"pywalfox-slots: no slot of a palette: ($slots | columns)"
    assert ($slots | values | all { $in =~ '^#[0-9a-fA-F]{6}$' }) $"pywalfox-slots: not #rrggbb: ($slots | to nuon)"
    $slots
}

def pywalfox-colors []: nothing -> string {
    let colors = open (wal-colors-file)
    let slots = pywalfox-slots $colors.special.background $colors.special.foreground $colors.colors.color4 $colors.colors.color5

    let solved = $colors.colors | merge $slots
    assert equal ($solved | columns) ($colors.colors | columns) "pywalfox-colors: a solved slot the palette lacks"

    $"($colors | upsert colors $solved | to json --indent 2)\n"
}

# pywalfox's default dark and light templates as chrome variables, for a profile without the extension.
def chrome-colors [p: any]: nothing -> string {
    if $p == null { return "" }
    assert ($p.light in ["0" "1"]) $"chrome-colors: the palette's light flag is ($p.light)"

    let bg = $p.bg | hex-to-rgb
    let s = if $p.light == "1" {
        {bg: $bg, light: $WHITE, extra: ($bg | shade $SHADE_CHROME), accent: $p.c4, accent2: $p.c5, text: $p.fg, focus: $p.fg}
    } else {
        {bg: $bg, light: (mix $bg $WHITE 0.06), extra: (mix $bg $WHITE 0.18), accent: $p.c10, accent2: $p.c13, text: $p.c15, focus: "#ffffff"}
    }
    # extra, the field, is the surface nearest the text: readable there is readable on all three
    let text = $s | select text focus | update cells { hex-to-rgb | readable-on $s.extra }
    let icon = $s | select accent accent2 | update cells { hex-to-rgb | readable-on $s.light --ratio $ACCENT2_RATIO }
    let s = $s | merge $text | merge $icon | insert on_accent ($bg | readable-on $icon.accent) | update cells { rgb-to-hex --prefix "#" }

    let vars = {
        lwt-accent-color: $s.bg, lwt-accent-color-inactive: $s.bg, lwt-text-color: $s.text
        toolbar-bgcolor: $s.light, toolbar-color: $s.focus
        toolbar-field-background-color: $s.extra, toolbar-field-color: $s.text
        toolbar-field-focus-background-color: $s.extra, toolbar-field-focus-color: $s.focus
        toolbar-field-border-color: $s.light, toolbar-field-focus-border-color: $s.light
        tab-selected-bgcolor: $s.light, tab-selected-textcolor: $s.focus, tab-loading-fill: $s.accent
        toolbarbutton-icon-fill: $s.accent, toolbarbutton-icon-fill-attention: $s.accent2
        lwt-tab-line-color: $s.light, lwt-toolbar-field-highlight: $s.accent, lwt-toolbar-field-highlight-text: $s.on_accent
        arrowpanel-background: $s.light, arrowpanel-color: $s.text, arrowpanel-border-color: $s.light
        sidebar-background-color: $s.light, sidebar-text-color: $s.text
    }

    assert ($vars | values | all { $in =~ '^#[0-9a-fA-F]{6}$' }) $"chrome-colors: not #rrggbb: ($vars | to nuon)"
    let lines = $vars | items {|k, v| $"    --($k): ($v) !important;" } | str join "\n"

    $":root {\n($lines)\n}\n"
}

# Firefox's in-content pages (error pages, about:preferences, dialogs) paint their primary buttons and links from its
# own accent token, violet, which pywalfox's theme never reaches: the palette's accent replaces it.
def content-colors [p: any]: nothing -> string {
    if $p == null { return "" }

    let bg = $p.bg | hex-to-rgb
    let accent = $p.c4 | hex-to-rgb | readable-on $bg --ratio $CONTENT_ACCENT_RATIO
    let hex = {|c| $c | rgb-to-hex --prefix "#" }
    let toward = if $p.light == "1" { "black" } else { "white" }

    let vars = {
        color-accent-primary: (do $hex $accent)
        color-accent-primary-hover: $"color-mix\(in srgb, (do $hex $accent), ($toward) 12%\)"
        color-accent-primary-active: $"color-mix\(in srgb, (do $hex $accent), ($toward) 24%\)"
        button-text-color-primary: (do $hex ($bg | readable-on $accent))
        link-color: (do $hex $accent)
        focus-outline-color: (do $hex $accent)
    }

    assert ($vars | values | all { $in !~ '[;{}]' }) $"content-colors: a value ends its rule: ($vars | to nuon)"
    let lines = $vars | items {|k, v| $"        --($k): ($v) !important;" } | str join "\n"

    $"@-moz-document url-prefix\(\"about:\"\), url-prefix\(\"chrome:\"\) {\n    :root {\n($lines)\n    }\n}\n"
}

export def theme [cfg: record, wallpaper: string] {
    # each file below is read through userChrome.css's imports only
    let imported = open --raw config/userChrome.css | parse --regex '@import url\("(?<file>[^"]+)"\)' | get file
    assert ("dotfiles-style.css" in $imported) "firefox: userChrome.css imports no dotfiles-style.css"
    assert ("dotfiles-font.css" in $imported) "firefox: userChrome.css imports no dotfiles-font.css"
    let font = mozilla-chrome-font
    let palette = palette-load
    let colors = chrome-colors $palette
    let content = content-colors $palette
    # in the theme verb, so toggle-glass.nu's rerun makes it solid; firefox reads it at its next start
    let style = chrome-style (opacity-boost $cfg --toggled)

    let files = [
        (mozilla-profiles ($nu.home-dir | path join $HOME_DIR profiles.ini)
            | each {|dir|
                [
                    (file-text ($dir | path join chrome dotfiles-style.css) $style --generated)
                    (file-text ($dir | path join chrome dotfiles-font.css) $font --generated)
                    (if $content != "" { file-text ($dir | path join chrome userContent.css) $content })
                ]
            })
        (tor-profiles | each {|dir|
            [
                (file-text ($dir | path join chrome dotfiles-style.css) $style --generated)
                (file-text ($dir | path join chrome dotfiles-font.css) $font --generated)
                (file-text ($dir | path join chrome dotfiles-colors.css) $colors --generated)
            ]
        })
        (if $palette != null { file-text (xdg cache wal pywalfox wal colors.json) (pywalfox-colors) --generated })
    ]

    let socket = $env.TMPDIR? | default /tmp | path join $"pywalfox_socket_(^id -u | str trim)"
    if (which pywalfox | is-empty) or not ($socket | path exists) { return $files }

    # the extension keeps its own dark/light mode apart from the colors: left on light, a dark palette paints light
    assert ($palette == null or $palette.light in ["0" "1"]) "firefox: neither pywalfox mode fits the palette"
    let mode = if $palette != null and $palette.light == "1" { "light" } else { "dark" }

    $files | append (exec pywalfox-update [sh -c 'pywalfox "$0" && pywalfox update' $mode])
}

# An engine as the one the policy adds and makes the default.
def search-engines [engine: record]: nothing -> record {
    assert ($engine.name | is-not-empty) $"search-engines: the default is picked by name, ($engine.url) has none"
    assert ($engine.url | str contains $SEARCH_TERMS) $"search-engines: ($engine.url) has no place for the query"
    let added = {Name: $engine.name, URLTemplate: $engine.url, Method: GET}
    {Add: [(if $engine.alias? == null { $added } else { $added | insert Alias $engine.alias })], Default: $engine.name}
}

export def system [cfg: record] {
    let extra = if (owner-system-unlocked) { glob ($SECRETS_DIR | path join * config firefox-policies.json) | sort | each { open $in } } else { [] }

    # the engine goes in before the fold, so engines a secrets policy appends stay; its Default after, so search_url wins
    let engine = search-engine $cfg.deps."base/xdg".search_url $SEARCH_TERMS
    let own = open config/policies.json
    let forced = $own.policies.ExtensionSettings | transpose id spec | where spec.installation_mode == force_installed | get id
    assert equal ($forced | sort) ($FORCED_EXTENSIONS | sort) "firefox: extensions_off offers other ids than policies.json installs"
    assert equal ($EXTENSION_NAMES | columns | sort) ($FORCED_EXTENSIONS | sort) "firefox: an extension without a name in the settings"
    let blocked = $own.policies.ExtensionSettings | columns | append $cfg.extensions_off | uniq
    assert equal ($blocked | length) ($own.policies.ExtensionSettings | columns | length) "firefox: extensions_off names an unknown id"
    assert ($SAFE_BROWSING_PREFS | all { $in in $own.policies.Preferences }) "firefox: a safe browsing pref policies.json lacks"
    let base = $own | upsert policies.SearchEngines (search-engines $engine)
    let doc = $extra | reduce --fold $base {|it, acc| $acc | merge deep --strategy append $it }
        | upsert policies.SearchEngines.Default $engine.name

    # dropping an id from the policy only unlocks it, firefox keeps the installed copy; blocked removes it
    let extensions = $cfg.extensions_off | reduce --fold $doc.policies.ExtensionSettings {|id, acc|
        $acc | upsert $id {installation_mode: blocked}
    }

    let prefs = $SAFE_BROWSING_PREFS | reduce --fold $doc.policies.Preferences {|key, acc| $acc | upsert $key $cfg.safe_browsing }
    let doc = $doc | upsert policies.ExtensionSettings $extensions | upsert policies.OfferToSaveLogins $cfg.save_logins
        | upsert policies.Preferences $prefs

    let engines = $doc.policies.SearchEngines
    assert ($engines.Default in $engines.Add.Name) $"firefox: the default engine ($engines.Default) is not added"
    assert (open --raw config/autoconfig.js | str contains '"mozilla.cfg"') "firefox: autoconfig.js loads another file than mozilla.cfg"

    [
        (file-text $POLICIES $"($doc | to json --indent 2)\n")
        # the new tab url is settable only from autoconfig in the install dir; mozilla.cfg reads each home at runtime
        (if ($FIREFOX_DIR | path exists) {
            [
                (file-copy config/autoconfig.js ($FIREFOX_DIR | path join defaults pref autoconfig.js))
                (file-copy config/mozilla.cfg ($FIREFOX_DIR | path join mozilla.cfg))
            ]
        })
    ]
}
