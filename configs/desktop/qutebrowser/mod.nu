use module.nu *
use ../../core/wallust/scripts/palette.nu *
use ../../core/wallust/scripts/font.nu [font-load]
use ../../base/xdg/mod.nu [search-engine]
use homelab.nu [homelab-lab-read]
use std/assert

# the homelab's interface for desktop clients; its start route says whether the lab serves the page's status and icons.
# meta.inputs needs a const: homelab-lab-path's default, as configs/secrets/weblinks has it
const LAB_JSON = "~/projects/homelab/src/generated/lab.json"

# volatile: the block lists age out between applies, which no input of the module records
export const meta = {
    # base/xdg: its search_url is the default engine
    deps: [core/wallust], reads: [desktop/hyprland base/xdg], volatile: true, inputs: [$LAB_JSON], packages: {pacman: [qutebrowser python-adblock]}
}

export const options = {
    search_method: {
        type: string
        default: "GET"
        choices: [GET POST]
        doc: "The startpage's search form method; most engines, the homelab's searxng too, take GET; POST works only in qutebrowser"
        label: "Search method"
        scope: user
    }
    tabs_position: {
        type: string
        default: "top"
        choices: [top bottom left right]
        doc: "Where the tab bar sits"
        label: "Tab bar position"
        scope: user
    }
    tabs_show: {
        type: string
        default: "multiple"
        choices: [always never multiple switching]
        doc: "When the tab bar shows: always, never, with more than one tab, or while switching"
        label: "Tab bar shown"
        scope: user
    }
    statusbar_show: {
        type: string
        default: "in-mode"
        choices: [always never in-mode]
        doc: "When the status bar shows; in-mode, only outside normal mode"
        label: "Status bar shown"
        scope: user
    }
    startpage_links: {
        type: list<record>
        default: []
        doc: "Start page links, also firefox's home: {group, sub?, name, url}; for a profile without secrets, whose weblinks module writes them"
        label: "Start page links"
        scope: user
    }
    # qutebrowser never updates them itself
    lists_max_age_days: {
        type: int
        default: 7
        min: 1
        max: 90
        doc: "Age at which the adblock lists are fetched again on the next apply"
        label: "Block list refresh (days)"
        scope: user
    }
}

const LISTS = [adblock-cache.dat blocked-hosts]
const FETCH_QUIT_MS = 60000
const FETCH_TIMEOUT = 90
# how often the fetch looks for the rewritten lists; the update itself takes about a second
const FETCH_POLL = 250ms
const FETCH_TRIES = 2
# QtWebEngine's gpu fallback lines under offscreen, never the reason a fetch failed
const FETCH_NOISE = 'QRhi|RHI|Vulkan|GBM|GPUInfo|createPlatformVulkanInstance'
# the bar's palette knobs, so the startpage's hues match it
const BAR_THEME = path self ../quickshell/config/theme.json
# the startpage before the first theme; accent2 also when every pool colour sits on the urgent hue
const FALLBACK = {
    bg: "#0d1117" surface: "#161b22" fg: "#c9d1d9" muted: "#8b949e" accent: "#58a6ff" accent2: "#d2a8ff" urgent: "#f85149"
}
const COLOR = '^#[0-9a-fA-F]{6}$'
const CHROME_COLORS = "wal/qutebrowser-colors.json"
const CHROME_ALT_SHADE = 0.03
const STARTPAGE_SURFACE_SHADE = 0.06

# base/xdg's search engine with qutebrowser's {} for the query
def search-url [cfg: record]: nothing -> string {
    let url = search-engine $cfg.deps."base/xdg".search_url "{}" | get url
    assert ($url | str contains "{}") $"qutebrowser: every search opens the same ($url)"
    assert ($url =~ '^https?://') $"qutebrowser: the search engine ($url) is no web page"
    $url
}

def lists-paths []: nothing -> list<path> {
    assert equal ($LISTS | uniq) $LISTS "qutebrowser: one block list counted as two"
    $LISTS | each {|f| xdg data qutebrowser $f }
}

# Each list's modification time, null for one not there: a record per list, as each drops a bare null.
def lists-modified []: nothing -> list<record<modified: any>> {
    let modified = lists-paths | each {|file| {modified: (if ($file | path exists) { ls $file | first | get modified })} }
    assert equal ($modified | length) ($LISTS | length) "qutebrowser: a missing list left no row"
    $modified
}

# Both lists rewritten since before: qutebrowser writes them once every download of an update went through.
def lists-written [before: list<record<modified: any>>]: nothing -> bool {
    assert equal ($before | length) ($LISTS | length) "qutebrowser: zip would skip a list and call the fetch done"
    lists-modified | zip $before | all {|p| $p.0.modified != null and $p.0.modified != $p.1.modified }
}

def lists-ready [max_age_days: int]: nothing -> bool {
    assert ($max_age_days > 0) $"qutebrowser: lists of ($max_age_days) days are never fresh, every apply fetches"
    lists-paths | all {|f|
        ($f | path exists) and (ls $f | first | ($in.size | into int) > 0 and (date now) - $in.modified < ($max_age_days * 1day))
    }
}

export def link [cfg: record] {
    let dir = xdg config qutebrowser
    assert ($cfg.tabs_position in $options.tabs_position.choices) $"qutebrowser: no tab bar at ($cfg.tabs_position)"
    let conf = file-render config/config.py ($dir | path join config.py) {
        TABS_POSITION: $cfg.tabs_position, TABS_SHOW: $cfg.tabs_show, STATUSBAR_SHOW: $cfg.statusbar_show
        # a JSON string's body is a valid Python string body: a quote or backslash in the url stays escaped
        SEARCH: (search-url $cfg | to json | str substring 1..-2)
    }
    assert ($conf.content !~ '@[A-Z_]+@') "qutebrowser: config.py keeps a placeholder"
    assert ($conf.content | str contains $"\nc.tabs.show = \"($cfg.tabs_show)\"\n") "qutebrowser: config.py ignores tabs_show"

    [
        $conf
        # startpage.html loads weblinks/links.js, the owner's secrets module's otherwise
        (if ($cfg.startpage_links | is-not-empty) and not (profile-has secrets) {
            file-text (xdg data weblinks links.js) $"const weblinks = ($cfg.startpage_links | to json --raw);\n"
        })
        (step lists-fetch ($cfg.lists_max_age_days | into string) --network --done=(lists-ready $cfg.lists_max_age_days))
    ]
}

# Fetches adblock lists windowless, never beside a running one (its quit goes over ipc); ends once both lists rewrite.
export def lists-fetch [max_age_days: string] {
    assert ($max_age_days =~ '^[1-9][0-9]*$') $"qutebrowser: ($max_age_days) is no number of days"
    assert ($FETCH_TRIES > 0) "qutebrowser: the lists are never fetched"
    if (process-running qutebrowser) { return }

    # the install chain's first try once ended at once with no lists: one retry, and the warning carries its stderr
    mut said = ""

    for _ in 1..$FETCH_TRIES {
        $said = lists-fetch-once
        if (lists-ready ($max_age_days | into int)) { return }
    }

    let why = if $said == "" { "" } else { $": ($said)" }
    log-warn $"qutebrowser: block lists not fetched, dot apply --user --force desktop/qutebrowser retries($why)"
}

# One windowless fetch; its stderr's last lines when it ended before the lists were written, else empty.
def lists-fetch-once []: nothing -> string {
    # qutebrowser's own quit comes first: timeout's TERM is for a hung one
    assert ($FETCH_QUIT_MS / 1000 < $FETCH_TIMEOUT) $"qutebrowser: killed after ($FETCH_TIMEOUT)s, before it quits itself"
    assert ("list download failed" !~ $FETCH_NOISE) "qutebrowser: the reason of a failed fetch is filtered as noise"
    let before = lists-modified

    job spawn {
        let run = with-env {QT_QPA_PLATFORM: offscreen} {
            ^timeout $FETCH_TIMEOUT qutebrowser --nowindow ":adblock-update" $":cmd-later ($FETCH_QUIT_MS) quit" | complete
        }
        $run.stderr | lines | where $it !~ $FETCH_NOISE | last 3 | str join " / " | job send 0
    } | ignore

    mut said: any = null
    while $said == null and not (lists-written $before) {
        $said = try { job recv --timeout $FETCH_POLL } catch { null }
    }

    if $said == null {
        ps | where ppid == $nu.pid and name == "timeout" | each {|p| ^kill -TERM $p.pid } | ignore
        job recv | ignore
        return ""
    }

    $"($said)"
}

# The lab's start origin once its start route sets startpage (status.json and icons served), else null: before, the
# page would poll a 404 every minute.
def lab-origin []: nothing -> any {
    if not (platform-has homelab) { return null }
    let start = homelab-lab-read | get lab | get --optional routes.start
    if ($start.startpage? | default false) != true { return null }
    assert ($start.host !~ '[/\s]') $"qutebrowser: ($start.host) is more than the start route's host"
    assert ($start.host != "") "qutebrowser: the start route has no host, the page would poll itself"
    $"https://($start.host)"
}

def bar-knobs []: nothing -> record {
    let defaults = {
        foregroundContrast: $FOREGROUND_RATIO accentMinSaturation: $ACCENT_SATURATION_MIN accentMinValue: $ACCENT_VALUE_MIN
        textContrast: $TEXT_RATIO
    }

    let bar = open $BAR_THEME | get --optional palette | default {}
    # a knob the bar renamed would keep its default here and drift from it
    let missing = $defaults | columns | where $it not-in ($bar | columns)
    assert ($missing | is-empty) $"qutebrowser: the bar's theme.json has no ($missing | str join ' ')"
    let knobs = $defaults | merge $bar
    assert ($knobs.accentMinSaturation <= 1) $"qutebrowser: a saturation of ($knobs.accentMinSaturation), 1 is the most"
    assert ($knobs.accentMinValue <= 1) $"qutebrowser: a value of ($knobs.accentMinValue), 1 is the most"
    assert ($knobs.textContrast >= 1) $"qutebrowser: a contrast of ($knobs.textContrast), 1 is no contrast"
    $knobs
}

def accent-from [p: record, knobs: record]: nothing -> list<float> {
    assert equal ($p.c4 | length) 3 $"qutebrowser: the accent slot is ($p.c4), not an rgb"
    $p.c4 | vivify $knobs.accentMinSaturation $knobs.accentMinValue
}

# the bar's roles from the wal palette (Commons/Palette.js conditionPalette), each raised to its textContrast
def startpage-colors []: nothing -> record {
    let p = palette-rgb "qutebrowser startpage"
    if $p == null {
        let fallback = $FALLBACK | rename --block { str uppercase }
        assert ($fallback | values | all { $in =~ $COLOR }) $"qutebrowser: a fallback colour css cannot read: ($fallback)"
        return $fallback
    }

    let knobs = bar-knobs
    let bg = $p.bg | condition-bg

    # text sits on the panel, a mix of surface and bg: readable on surface is readable on any mix of the two
    let surface = $bg | shade $STARTPAGE_SURFACE_SHADE
    let accent = accent-from $p $knobs

    let colors = {
        BG: $bg
        SURFACE: $surface
        FG: ($p.fg | readable-on $surface --ratio $knobs.foregroundContrast)
        MUTED: ($p.c8 | readable-on $surface --ratio $knobs.textContrast)
        ACCENT: ($accent | readable-on $surface --ratio $knobs.textContrast)
        ACCENT2: (
            accent2-from $p $accent $bg --saturation $knobs.accentMinSaturation --value $knobs.accentMinValue
            | readable-on $surface --ratio $knobs.textContrast
        )
        # the urgent slot, a lab service's down dot
        URGENT: ($p.c1 | readable-on $surface --ratio $knobs.textContrast)
    } | update cells { rgb-to-hex --prefix "#" }
    # the page before the first theme has the same roles
    assert equal ($colors | columns | sort) ($FALLBACK | columns | str uppercase | sort) "qutebrowser: a startpage role without its fallback"
    assert ($colors | values | all { $in =~ $COLOR }) $"qutebrowser: a startpage colour css cannot read: ($colors)"
    $colors
}

# config.py's chrome roles, conditioned like the startpage; config.py falls back to the raw slots without it.
def chrome-colors []: nothing -> any {
    let p = palette-rgb "qutebrowser chrome"
    if $p == null { return null }
    let bg = $p.bg | condition-bg

    # alt rows and tabs are the lower-contrast surface: text readable on it is readable on bg too
    let alt = $bg | shade $CHROME_ALT_SHADE
    let fg = $p.fg | readable-on $alt
    let accent = accent-from $p (bar-knobs)
    let selection = $p.c8 | selection-pair $fg
    assert equal ($selection | length) 2 $"qutebrowser: a selection is a background and its text, not ($selection)"

    let colors = {
        bg: $bg
        bg_alt: $alt
        fg: $fg
        muted: ($p.c8 | readable-on $alt --ratio $ACCENT2_RATIO)
        accent: ($accent | readable-on $alt)
        green: ($p.c2 | readable-on $alt)
        red: ($p.c1 | readable-on $alt)
        selection_bg: $selection.0
        selection_fg: $selection.1
        selection_match: ($accent | readable-on $selection.0 --ratio $ACCENT2_RATIO)
        hint_bg: $accent
        hint_fg: ($bg | readable-on $accent)
        hint_match: ($p.c1 | readable-on $accent --ratio $ACCENT2_RATIO)
    } | update cells { rgb-to-hex --prefix "#" }
    assert ($colors | values | all { $in =~ $COLOR }) $"qutebrowser: a chrome colour Qt cannot read: ($colors)"
    let unread = $colors | columns | where {|role| not (open --raw config/config.py | str contains $"_role\(\"($role)\",") }
    assert ($unread | is-empty) $"qutebrowser: config.py never reads ($unread | str join ' ')"
    $colors
}

# Without a running instance the command would start one.
export def config-source []: nothing -> nothing {
    if not (process-running qutebrowser) { return }
    ^qutebrowser :config-source
}

export def theme [cfg: record, wallpaper: string] {
    # config.py reads both, and the chrome roles change with every palette, so the reload hangs off them
    let reload = then-step config-source
    let chrome = chrome-colors
    let dest = xdg config qutebrowser startpage.html
    let font = font-load
    let glass = opacity-shell (opacity-boost $cfg --toggled) | $in * 100 | math round
    assert ($glass <= 100) $"qutebrowser: a panel ($glass)% opaque"
    assert ($glass > 0) "qutebrowser: the startpage's panels are invisible"

    let startpage = file-render config/startpage.html $dest ({
        WALLPAPER: $"file://(xdg cache wal wallpaper)"
        LINKS: $"file://(xdg data weblinks links.js)"
        LAB: (lab-origin | to json)
        RADIUS: $RADIUS_PX
        EDGE: ($EDGE_ALPHA * 100 | math round)
        GLASS: $glass
        FONT: $font.family
        FONT_SIZE: $font.ui_size
        SEARCH: (search-url $cfg | to json)
        METHOD: $cfg.search_method
    } | merge (startpage-colors)) --generated --then $reload
    assert ($startpage.content !~ '@[A-Z0-9_]+@') "qutebrowser: the startpage keeps a placeholder"
    assert ($cfg.search_method in $options.search_method.choices) $"qutebrowser: no form method ($cfg.search_method)"

    [
        (if $chrome != null { file-text (xdg cache $CHROME_COLORS) ($chrome | to json --indent 2) --generated --then $reload })
        $startpage
    ]
}
