use module.nu *
use ../../core/wallust/scripts/palette.nu *
use ../../core/wallust/scripts/font.nu [font-load]
use ../../base/xdg/mod.nu [search-engine]
use homelab.nu [homelab-lab-read]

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
const FETCH_QUIT_MS = "60000"
const FETCH_TIMEOUT = "90"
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
const CHROME_COLORS = "wal/qutebrowser-colors.json"
const CHROME_ALT_SHADE = 0.03
const STARTPAGE_SURFACE_SHADE = 0.06

# base/xdg's search engine with qutebrowser's {} for the query
def search-url [cfg: record]: nothing -> string { search-engine $cfg.deps."base/xdg".search_url "{}" | get url }

def lists-paths []: nothing -> list<path> { $LISTS | each {|f| xdg data qutebrowser $f } }

# Each list's modification time, null for one not there: a record per list, as each drops a bare null.
def lists-modified []: nothing -> list<record<modified: any>> {
    lists-paths | each {|file| {modified: (if ($file | path exists) { ls $file | first | get modified })} }
}

# Both lists rewritten since before: qutebrowser writes them once every download of an update went through.
def lists-written [before: list<record<modified: any>>]: nothing -> bool {
    lists-modified | zip $before | all {|p| $p.0.modified != null and $p.0.modified != $p.1.modified }
}

def lists-ready [max_age_days: int]: nothing -> bool {
    lists-paths | all {|f|
        ($f | path exists) and (ls $f | first | ($in.size | into int) > 0 and (date now) - $in.modified < ($max_age_days * 1day))
    }
}

export def link [cfg: record] {
    let dir = xdg config qutebrowser
    [
        (file-render config/config.py ($dir | path join config.py) {
            TABS_POSITION: $cfg.tabs_position, TABS_SHOW: $cfg.tabs_show, STATUSBAR_SHOW: $cfg.statusbar_show
            # a JSON string's body is a valid Python string body: a quote or backslash in the url stays escaped
            SEARCH: (search-url $cfg | to json | str substring 1..-2)
        })
        # startpage.html loads weblinks/links.js, the owner's secrets module's otherwise
        (if ($cfg.startpage_links | is-not-empty) and not (profile-has secrets) {
            file-text (xdg data weblinks links.js) $"const weblinks = ($cfg.startpage_links | to json --raw);\n"
        })
        (step lists-fetch ($cfg.lists_max_age_days | into string) --network --done=(lists-ready $cfg.lists_max_age_days))
    ]
}

# Fetches adblock lists windowless, never beside a running one (its quit goes over ipc); ends once both lists rewrite.
export def lists-fetch [max_age_days: string] {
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
    $"https://($start.host)"
}

def bar-knobs []: nothing -> record {
    let defaults = {
        foregroundContrast: $FOREGROUND_RATIO accentMinSaturation: $ACCENT_SATURATION_MIN accentMinValue: $ACCENT_VALUE_MIN
        textContrast: $TEXT_RATIO
    }

    $defaults | merge (open $BAR_THEME | get --optional palette | default {})
}

def accent-from [p: record, knobs: record]: nothing -> list<float> {
    $p.c4 | vivify $knobs.accentMinSaturation $knobs.accentMinValue
}

# the bar's roles from the wal palette (Commons/Palette.js conditionPalette), each raised to its textContrast
def startpage-colors []: nothing -> record {
    let p = palette-rgb "qutebrowser startpage"
    if $p == null { return ($FALLBACK | rename --block { str uppercase }) }

    let knobs = bar-knobs
    let bg = $p.bg | condition-bg

    # text sits on the panel, a mix of surface and bg: readable on surface is readable on any mix of the two
    let surface = $bg | shade $STARTPAGE_SURFACE_SHADE
    let accent = accent-from $p $knobs
    let hex = {|c| $c | rgb-to-hex --prefix "#" }

    {
        BG: (do $hex $bg)
        SURFACE: (do $hex $surface)
        FG: (do $hex ($p.fg | readable-on $surface --ratio $knobs.foregroundContrast))
        MUTED: (do $hex ($p.c8 | readable-on $surface --ratio $knobs.textContrast))
        ACCENT: (do $hex ($accent | readable-on $surface --ratio $knobs.textContrast))
        ACCENT2: (do $hex (accent2-from $p $accent $bg --saturation $knobs.accentMinSaturation --value $knobs.accentMinValue | readable-on $surface --ratio $knobs.textContrast))
        # the urgent slot, a lab service's down dot
        URGENT: (do $hex ($p.c1 | readable-on $surface --ratio $knobs.textContrast))
    }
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
    let hex = {|c| $c | rgb-to-hex --prefix "#" }

    {
        bg: (do $hex $bg)
        bg_alt: (do $hex $alt)
        fg: (do $hex $fg)
        muted: (do $hex ($p.c8 | readable-on $alt --ratio $ACCENT2_RATIO))
        accent: (do $hex ($accent | readable-on $alt))
        selection_bg: (do $hex $selection.0)
        selection_fg: (do $hex $selection.1)
        selection_match: (do $hex ($accent | readable-on $selection.0 --ratio $ACCENT2_RATIO))
        hint_bg: (do $hex $accent)
        hint_fg: (do $hex ($bg | readable-on $accent))
        hint_match: (do $hex ($p.c1 | readable-on $accent --ratio $ACCENT2_RATIO))
    }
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

    let startpage = file-render config/startpage.html $dest ({
        WALLPAPER: $"file://(xdg cache wal wallpaper)"
        LINKS: $"file://(xdg data weblinks links.js)"
        LAB: (lab-origin | to json)
        RADIUS: $RADIUS_PX
        EDGE: ($EDGE_ALPHA * 100 | math round)
        GLASS: (opacity-shell (opacity-boost $cfg --toggled) | $in * 100 | math round)
        FONT: $font.family
        FONT_SIZE: $font.ui_size
        SEARCH: (search-url $cfg | to json)
        METHOD: $cfg.search_method
    } | merge (startpage-colors)) --generated --then $reload

    [
        (if $chrome != null { file-text (xdg cache $CHROME_COLORS) ($chrome | to json --indent 2) --generated --then $reload })
        $startpage
    ]
}
