use std/assert
use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]
use scripts/reclaim.nu [RECLAIM reclaim-target reclaim-wanted]

# what search_url names the query by; each browser writes its own placeholder for it
const SEARCH_QUERY = "{query}"
# the default engines: the homelab's searxng on a homelab machine, else duckduckgo
const SEARCH_ENGINE_HOMELAB = {name: SearXNG, url: $"https://search.($HOMELAB.domain)/search?q=($SEARCH_QUERY)", alias: sx}
const SEARCH_ENGINE_OFF_HOMELAB = {name: DuckDuckGo, url: $"https://duckduckgo.com/?q=($SEARCH_QUERY)", alias: ddg}

export const options = {
    browser: {
        type: list<string>
        default: [firefox.desktop]
        doc: "Desktop entries for web pages and links, first wins"
        label: "Browser"
        group: apps
        scope: user
    }
    # machine: firefox's and chromium's policies are /etc's, one for every login
    search_url: {
        type: string?
        default: null
        doc: ($"Every browser's default search engine, ($SEARCH_QUERY) is the query; unset, the homelab's searxng on a "
            + "homelab machine, else duckduckgo")
        label: "Search engine URL"
        group: apps
        # an http(s) url with a host and the query; a browser names the engine after the host
        pattern: '^https?://[^/?#\s]+\S*\{query\}\S*$'
    }
    editor: {
        type: list<string>
        default: [neovide.desktop nvim.desktop org.gnome.TextEditor.desktop]
        doc: "Desktop entries for text, source and config files, first wins"
        label: "Text editor"
        group: apps
        scope: user
    }
    file_manager: {
        type: list<string>
        default: [org.kde.dolphin.desktop nemo.desktop]
        doc: "Desktop entries for folders, first wins"
        label: "File manager"
        group: apps
        scope: user
    }
    pdf_viewer: {
        type: list<string>
        default: [org.kde.okular.desktop org.pwmt.zathura.desktop]
        doc: "Desktop entries for PDFs, first wins"
        label: "PDF viewer"
        group: apps
        scope: user
    }
    image_viewer: {
        type: list<string>
        default: [feh.desktop nsxiv.desktop]
        doc: "Desktop entries for images, first wins (raw photos stay with rawtherapee)"
        label: "Image viewer"
        group: apps
        scope: user
    }
    media_player: {
        type: list<string>
        default: [mpv.desktop]
        doc: "Desktop entries for audio and video, first wins"
        label: "Media player"
        group: apps
        scope: user
    }
    autostart_hidden: {
        type: list<string>
        default: [print-applet geoclue-demo-agent remmina-applet app.fluxer.FluxerDesktop]
        doc: "XDG autostart entries hidden from the session, by desktop file id"
        label: "Hidden autostart entries"
        scope: user
    }
}

# The default engine of search_url ({name, url, alias?}), the url with placeholder for the query: firefox's and
# chromium's {searchTerms}, qutebrowser's {}.
export def search-engine [search_url: any, placeholder: string]: nothing -> record {
    assert ($placeholder != "") "search-engine: the browser's url would drop the query"
    let engine = if $search_url != null {
        {name: ($search_url | url parse | get host | str replace --regex '^www\.' ''), url: $search_url}
    } else if (platform-has homelab) { $SEARCH_ENGINE_HOMELAB } else { $SEARCH_ENGINE_OFF_HOMELAB }

    assert ($engine.url | str contains $SEARCH_QUERY) $"search-engine: ($engine.url) has no place for the query"
    let own = $engine | update url { str replace $SEARCH_QUERY $placeholder }
    assert ($own.name != "") $"search-engine: ($own.url) without a name"
    $own
}

const PAM_ENV = "/etc/security/pam_env.conf"
# app-dirs.conf's environment.d reaches only the graphical session; ssh and tty logins get these, or go creates ~/go
const PAM_LINES = [
    "XDG_CONFIG_HOME DEFAULT=@{HOME}/.config" "XDG_CACHE_HOME  DEFAULT=@{HOME}/.cache"
    "XDG_DATA_HOME   DEFAULT=@{HOME}/.local/share" "XDG_STATE_HOME  DEFAULT=@{HOME}/.local/state"
    "GOPATH          DEFAULT=@{HOME}/.local/share/go"
]

export def system [cfg: record] {
    # pam_env reads "NAME DEFAULT=value", any other line is an error in every login's journal
    assert ($PAM_LINES | all { $in =~ '^[A-Z_]+\s+DEFAULT=\S+$' }) $"xdg: not pam_env.conf lines: ($PAM_LINES | str join '; ')"
    step pam-env
}

# Replaces any other line for a variable it sets, so a changed value never leaves the old one ahead of it.
export def pam-env []: nothing -> nothing {
    let names = $PAM_LINES | each { split row " " | first }
    assert equal ($names | uniq --repeated) [] "pam-env: a variable set twice"
    let have = open --raw $PAM_ENV | lines
    let kept = $have | where {|l| $l in $PAM_LINES or ($l | split row --regex '\s+' | first) not-in $names }
    let missing = $PAM_LINES | where $it not-in $kept

    if ($missing | is-empty) and ($kept | length) == ($have | length) { return }
    let after = $kept ++ $missing
    let own = $after | where {|l| ($l | split row --regex '\s+' | first) in $names } | uniq | sort
    assert equal $own ($PAM_LINES | sort) $"pam-env: ($PAM_ENV) would hold another value for one of its variables"
    $after | to text | save --force $PAM_ENV
}

const DIRS = [desktop documents downloads music pictures videos sync vault .local/share/applications]
const CAPITALIZED = [Desktop Documents Downloads Music Pictures Projects Public Templates Videos]
const USER_DIRS = path self config/user-dirs.dirs
const PLASMA_MENU = "/etc/xdg/menus/plasma-applications.menu"

# A dir user-dirs.dirs names (DOCUMENTS, ...), from the repo: xdg-user-dir answers $HOME until this module applies.
export def user-dir [name: string]: nothing -> path {
    assert ($name =~ '^[A-Z]+$') $"user-dir: ($name) is no user-dirs.dirs name"
    let pattern = '^XDG_' + $name + '_DIR="\$HOME/(?<dir>.*)"$'
    let dir = open --raw $USER_DIRS | lines | parse --regex $pattern | get --optional 0.dir
    if $dir == null { error make {msg: $"xdg: user-dirs.dirs names no XDG_($name)_DIR under $HOME"} }
    assert ($dir != "") $"user-dir: ($name) is $HOME itself"
    $nu.home-dir | path join $dir
}

# the applications dir's mtime: an entry added or removed there re-evaluates the desktop database's staleness
export const meta = {inputs: ([~/.local/share/applications] ++ $RECLAIM.program)}

# update-desktop-database renames its cache into the dir, so the dir's mtime trails the cache's by under a millisecond:
# the slack covers the dir alone, an entry written just after the build still counts as newer
const DESKTOP_CACHE_SLACK = 1sec

const XBEL_NS = "http://www.freedesktop.org/standards/desktop-bookmarks"
const XBEL_END = "</xbel>"
const BOOKMARK_END = "</bookmark>"
# core/nas's automount; the share is browsed there, never through a link in $HOME
const NAS_MOUNT = "/mnt/homelab"
# the share's dir holding each device's syncthing backups (HOMELAB.nas.syncthing_folders paths are relative to it)
const NAS_SYNCTHING = "syncthing"
# a lab device's place in the places panel, in this order: its name and icon; one missing here shows by its own name.
# kio files every file:// mark under Places (Devices holds hardware only), so the title says these are backups
const DEVICE_PLACES = {
    pc: {title: PC, icon: computer}
    notebook: {title: Notebook, icon: computer-laptop}
    phone: {title: Phone, icon: smartphone}
    ipad: {title: iPad, icon: tablet}
}

# Each lab device's syncthing backups on the NAS, in DEVICE_PLACES' order, unknown devices after.
def device-places [nas: bool]: nothing -> list<record> {
    let folders = $HOMELAB.nas.syncthing_folders
    assert ($folders.path | all { $in !~ '^/' }) $"device-places: a folder outside the share: ($folders.path | str join ' ')"
    # a bare name has the share's whole syncthing dir as its parent
    assert ($folders.path | all { str contains "/" }) $"device-places: a folder of no device: ($folders.path | str join ' ')"
    let order = $DEVICE_PLACES | columns
    $HOMELAB.nas.syncthing_folders | uniq-by device
    | sort-by {|f| $order | enumerate | where item == $f.device | get --optional 0.index | default ($order | length) }
    | each {|f|
        let place = $DEVICE_PLACES | get --optional $f.device | default {title: $f.device, icon: folder-sync}
        let href = $"file://($NAS_MOUNT)/($NAS_SYNCTHING)/($f.path | path dirname)"
        {href: $href, title: $"($place.title) backup", icon: $place.icon, gtk: true, shown: $nas}
    }
}

# The places panel's marks; gtk: a sidebar bookmark, which only relabels gtk's built-in dirs (Desktop is none of them).
def places [nas: bool, projects: bool]: nothing -> list<record> {
    let h = $"file://($nu.home-dir)"

    let rows = [
        [href title icon gtk shown];
        [$h Home user-home false true] [$"($h)/desktop" Desktop user-desktop false true]
        [$"($h)/documents" Documents folder-documents true true] [$"($h)/downloads" Downloads folder-downloads true true]
        [$"($h)/music" Music folder-music true true] [$"($h)/pictures" Pictures folder-pictures true true]
        [$"($h)/videos" Videos folder-videos true true] [$"($h)/projects" Projects folder-development true $projects]
        [$"($h)/vault" Vault folder-locked true true] [trash:/ Trash user-trash false true]
        [$"($h)/sync" Sync folder-sync true true] [$"file://($NAS_MOUNT)" NAS folder-network true $nas]
    ] ++ (device-places $nas)

    # places-xbel finds a mark by its href
    assert equal ($rows.href | uniq --repeated) [] "places: two marks on one place"
    assert ("" not-in $rows.title) "places: a mark without a title"
    assert ($rows.icon | all { $in =~ '^[\w-]+$' }) $"places: no icon names: ($rows.icon | str join ' ')"
    $rows | where shown | each {|r|
        let icon = $'<metadata owner="http://freedesktop.org"><bookmark:icon name="($r.icon)" /></metadata>'
        let system = '<metadata owner="http://www.kde.org"><isSystemItem>true</isSystemItem></metadata>'

        $r | insert xml $'<bookmark href="($r.href)"><title>($r.title | xml-text)</title><info>($icon)($system)</info></bookmark>'
    }
}

# text as xml character data: a device's own name may hold & or <
def xml-text []: string -> string {
    let escaped = $in | str replace --all '&' '&amp;' | str replace --all '<' '&lt;' | str replace --all '>' '&gt;'
    assert ($escaped !~ '[<>]') $"xml-text: ($escaped) still opens a tag"
    $escaped
}

def bookmark-hrefs [text: string]: nothing -> list<string> {
    $text | parse --regex '<bookmark href="(?<href>[^"]+)"' | get href
}

# Where the bookmark of href sits in text, its closing tag included; null when text has none.
def bookmark-span [text: string, href: string]: nothing -> any {
    assert ($href !~ '["<>]') $"bookmark-span: ($href) ends its own attribute"
    let start = $text | str index-of $'<bookmark href="($href)"'
    if $start < 0 { return null }

    let length = $text | str substring $start.. | str index-of $BOOKMARK_END
    if $length < 0 { error make {msg: $"xdg: the places file never closes its bookmark of ($href)"} }
    {start: $start, end: ($start + $length + ($BOOKMARK_END | str length))}
}

# text without the device backup marks that marks no longer hold (a retired device, the share gated off): every mark
# under the NAS's syncthing dir is one dot wrote
def places-retired [text: string, marks: list<record>]: nothing -> string {
    let prefix = $"file://($NAS_MOUNT)/($NAS_SYNCTHING)/"
    assert ($marks | all { "href" in $in }) "places-retired: a mark without an href would retire every backup mark"
    let hrefs = bookmark-hrefs $text
    let left = $hrefs
    | where {|href| ($href | str starts-with $prefix) and $href not-in $marks.href }
    | reduce --fold $text {|href, kept|
        let span = bookmark-span $kept $href
        ($kept | str substring ..<$span.start) + ($kept | str substring $span.end..)
    }
    let foreign = {|all: list<string>| $all | where {|href| not ($href | str starts-with $prefix) } }
    assert equal (do $foreign (bookmark-hrefs $left)) (do $foreign $hrefs) "places-retired: a bookmark dot never wrote is gone"
    $left
}

# The live places file (kio rewrites it on every change) with the marks in their order and titles, so an apply writes
# only when one is gone, out of place or renamed. A mark kio holds keeps its own xml (kio adds an id) under the mark's
# title; other bookmarks stay where they are, but a device backup mark no longer among the marks goes.
export def places-xbel [file: path, marks: list<record>]: nothing -> string {
    assert equal ($marks.href | uniq --repeated) [] "places-xbel: one place marked twice"
    let live = if ($file | path exists) { places-retired (open --raw $file) $marks } else { "" }

    if not ($live | str contains $XBEL_END) {
        let head = $"<?xml version='1.0' encoding='UTF-8'?>\n<xbel xmlns:bookmark=\"($XBEL_NS)\">"
        return $"($head)($marks.xml | str join)($XBEL_END)"
    }

    let held = $marks | each {|m|
        let span = bookmark-span $live $m.href
        let kept = if $span == null { null } else { $live | str substring $span.start..<$span.end }
        let block = if $kept == null { $m.xml } else {
            # a block with no title element (kio's own, a self-closing one) stays as kio wrote it
            let title = $kept | parse --regex '(?<tag><title>[^<]*</title>)' | get --optional 0.tag
            if $title == null { $kept } else { $kept | str replace $title $"<title>($m.title | xml-text)</title>" }
        }
        $m | insert span $span | insert block $block | insert renamed ($kept != null and $block != $kept)
    }
    let order = $held | where span != null | sort-by span.start | get href
    if ($order == $marks.href) and not ($held | any {|m| $m.renamed }) { return $live }

    let blocks = $held.block
    # cut from the back, so the earlier spans stay where they were found
    let rest = $held | where span != null | sort-by span.start --reverse | reduce --fold $live {|m, text|
        ($text | str substring ..<$m.span.start) + ($text | str substring $m.span.end..)
    }
    let starts = $held | where span != null | get span.start
    let at = if ($starts | is-empty) { $rest | str index-of $XBEL_END } else { $starts | math min }
    let text = ($rest | str substring ..<$at) + ($blocks | str join) + ($rest | str substring $at..)
    let hrefs = bookmark-hrefs $text
    assert ($marks.href | all { $in in $hrefs }) $"places-xbel: a mark is missing from ($hrefs | str join ' ')"
    let foreign = bookmark-hrefs $live | where $it not-in $marks.href
    assert equal ($hrefs | where $it not-in $marks.href) $foreign "places-xbel: a foreign bookmark is lost or moved"
    $text
}

# mimeapps.list's value for desktop entries: each followed by a semicolon
def mime-entries [entries: list<string>]: nothing -> string {
    if ($entries | any { $in =~ '[;\s]' }) { error make {msg: $"xdg: not desktop file names: ($entries | to nuon)"} }
    $entries | each { $"($in);" } | str join
}

def mimeapps-values [cfg: record]: nothing -> record {
    let values = {
        BROWSER: (mime-entries $cfg.browser), EDITOR: (mime-entries $cfg.editor)
        FILE_MANAGER: (mime-entries $cfg.file_manager), FILE_MANAGER_FIRST: (mime-entries ($cfg.file_manager | first 1))
        PDF_VIEWER: (mime-entries $cfg.pdf_viewer), PDF_VIEWER_FIRST: (mime-entries ($cfg.pdf_viewer | first 1))
        IMAGE_VIEWER: (mime-entries $cfg.image_viewer), MEDIA_PLAYER: (mime-entries $cfg.media_player)
    }
    let named = open --raw config/mimeapps.list | parse --regex '@(?<key>[A-Z_]+)@' | get key | uniq
    assert ($named | all { $in in $values }) $"mimeapps-values: mimeapps.list wants ($named | str join ' ')"
    assert ($values | columns | all { $in in $named }) "mimeapps-values: an option mimeapps.list never uses"
    $values
}

export def link [cfg: record] {
    if ($cfg.autostart_hidden | any { $in !~ '^[\w.@+-]+$' }) {
        error make {msg: $"xdg: autostart_hidden ($cfg.autostart_hidden | to nuon) are not all desktop file ids"}
    }
    # xdg-user-dir falls back to $HOME for a dir that is not there
    let named = open --raw $USER_DIRS | lines | parse --regex '="\$HOME/(?<dir>.*)"$' | get dir
    assert ($named | all { $in in [projects ...$DIRS] }) $"xdg: user-dirs.dirs names a dir nothing creates: ($named | str join ' ')"

    let config = xdg config
    # core/nas mounts the share only for an unlocked owner, so the bookmark follows the same gate
    let nas = (owner-unlocked) and (platform-has homelab)
    let projects = home projects | path exists
    let portals = $config | path join xdg-desktop-portal
    let places = places $nas $projects
    # a mount nobody unlocked hangs every file dialog that shows it
    assert ($nas or not ($places.href | any { str contains $NAS_MOUNT })) "xdg: the share is marked where it is not mounted"
    let bookmarks = $places | where gtk | each { $"($in.href) ($in.title)" }
    let xbel = xdg data user-places.xbel
    assert ($bookmarks | all { $in !~ "\n" }) "xdg: a gtk bookmark over two lines"
    let links = $RECLAIM | where mode != move
        | where {|r| (reclaim-wanted $r) and (home $r.name | path type) not-in [dir file] }

    [
        (if not (home-dirs-done) { step home-dirs })
        (file-render config/mimeapps.list ($config | path join mimeapps.list) (mimeapps-values $cfg))
        (files-into $config config/user-dirs.conf config/user-dirs.dirs)
        (files-into ($config | path join environment.d) config/app-dirs.conf)
        (dropin xdg-document-portal.service services/doc-portal.conf --name 10-success-exit.conf)
        (dropin xdg-desktop-portal-gtk.service services/portal-gtk-session.conf --name 10-graphical-session.conf)
        ($links | each {|r| file-link (reclaim-target $r) (home $r.name) })
        (file-copy config/home.hidden (home .hidden))
        ($cfg.autostart_hidden | each {|id|
            let entry = $"[Desktop Entry]\nType=Application\nName=($id)\nHidden=true\n"
            # an app that enables its own autostart on first launch (fluxer) writes over the entry: dot writes it back
            file-text ($config | path join autostart $"($id).desktop") $entry --generated
        })
        (if (command-exists Hyprland) {[
            # the portal reads its routing only at start
            (file-copy config/hyprland-portals.conf ($portals | path join hyprland-portals.conf)
                --then (unit-restart xdg-desktop-portal.service --if-running))
            # kde's open-with reads $XDG_MENU_PREFIX applications.menu, which uwsm names after the compositor
            (if ($PLASMA_MENU | path exists) { files-into ($config | path join menus) config/hyprland-applications.menu })
        ]})
        # a user kde-portals.conf replaces plasma's whole file, so it repeats plasma's lines
        (if (command-exists startplasma-wayland) { files-into $portals config/kde-portals.conf })
        (file-text ($config | path join gtk-3.0 bookmarks) ($bookmarks | to text))
        (file-text $xbel (places-xbel $xbel $places) --generated)
        (if (command-exists update-desktop-database) and (desktop-database-stale) {
            exec "desktop database" [update-desktop-database (xdg data applications)]
        })
    ]
}

# Whether an entry under applications/ changed since update-desktop-database last wrote mimeinfo.cache.
def desktop-database-stale []: nothing -> bool {
    let dir = xdg data applications
    let cache = $dir | path join mimeinfo.cache
    assert ($DESKTOP_CACHE_SLACK > 0sec) "desktop-database-stale: every build would read as stale"

    if not ($cache | path exists) { return true }
    let built = ls $cache | get 0.modified
    if (ls --directory $dir | get 0.modified) > $built + $DESKTOP_CACHE_SLACK { return true }

    # one stat call for every entry, not one ls --long each; update-desktop-database writes intent.cache after
    # mimeinfo.cache, so its own *.cache outputs are no entries
    let entries = glob ($dir | path join "**" "*") | where $it != $dir and ($it | path parse | get extension) != "cache"

    ($entries | is-not-empty) and ((ls --directory ...$entries | get modified | math max) > $built)
}

# The dir a link reclaim needs in place: a link to nothing fails every mkdir through it.
def reclaim-parent [r: record]: nothing -> any {
    assert ($r.mode in [move link link-file]) $"reclaim-parent: ($r.name) has the mode ($r.mode)"
    if not (reclaim-wanted $r) { return null }
    let target = reclaim-target $r
    match $r.mode { "link" => $target, "link-file" => ($target | path dirname), _ => null }
}

# Whether home-dirs has nothing left to do; a reclaim whose target already exists waits for a manual merge.
def home-dirs-done []: nothing -> bool {
    assert ($DIRS ++ $CAPITALIZED | all { $in !~ '^/' }) "home-dirs-done: a dir outside the home"
    assert equal ($DIRS | uniq --repeated) [] "home-dirs-done: a dir named twice"
    let capitalized = $CAPITALIZED | each { home $in } | where { ($in | path type) == dir and (ls --all $in | is-empty) }

    let reclaim = $RECLAIM | where {|r|
        let target = reclaim-target $r
        let movable = ((home $r.name) | path type) in [dir file] and not ($target | path exists)
        let parent = reclaim-parent $r

        $movable or ($parent != null and ($parent | path type) != dir)
    }

    ($DIRS | all { (home $in | path type) == dir }) and ($capitalized | is-empty) and ($reclaim | is-empty)
}

export def home-dirs []: nothing -> nothing {
    assert ($CAPITALIZED | all { $in not-in $DIRS }) "home-dirs: a dir it makes and removes again"
    let inside = $RECLAIM | where {|r| $r.target == $r.name or ($r.target | str starts-with $"($r.name)/") }
    assert ($inside | is-empty) $"home-dirs: ($inside.name | str join ' ') would move into itself"
    assert ($RECLAIM.name | all { $in not-in $DIRS }) "home-dirs: a dir it makes and moves away again"

    mkdir ...($DIRS | each { home $in })

    # rmdir refuses one that is missing or holds files, which stays
    for dir in $CAPITALIZED { ^rmdir (home $dir) | complete | ignore }

    for r in $RECLAIM {
        let src = home $r.name
        let target = reclaim-target $r

        if ($src | path type) in [dir file] {
            if ($target | path exists) {
                print $"note: xdg: ($r.name): ($target) exists, left ($src) for a manual merge"
                continue
            }

            mkdir ($target | path dirname)
            mv $src $target
            if $r.mode != move { ^ln -s $target $src }
            print $"xdg: moved ($src) -> ($target)"
        }

        let parent = reclaim-parent $r
        if $parent != null { mkdir $parent }
    }
}
