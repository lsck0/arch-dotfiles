use module.nu *
use std/assert
use ../../base/xdg/mod.nu [user-dir]
use preserve.nu [preserve-aside]
use ../../core/wallust/scripts/editor.nu [editor-roles]
use ../../core/wallust/scripts/palette.nu [hex-to-rgb is-light palette-rgb rgb-to-hex shade]

export const meta = {
    packages: {
        pacman: [
            aseprite cava converseen drawy famistudio-bin feh gimp giflib gifsicle gpu-screen-recorder handbrake kdenlive
            krita kseexpr lmms lorien-bin rawtherapee sfxr-qt-bin sox tiled xdg-user-dirs xournalpp
        ]
        # the slicer for the Ender-3 V3 SE, which prusa-slicer in extra has no profile for; 2.5.4, built 2026-12-15
        flatpak: {com.orcaslicer.OrcaSlicer: 8028bffe8ad923113f06b99ecf15572f7214942eb0097b553d7608a9deaf0e73}
    }
}

const HERE = path self .
# without it famistudio takes the file for a fresh install and resets every key
const FAMISTUDIO_SETTINGS_VERSION = 11
const KRITA_BUILD_TIMEOUT_S = "900"
export const PHOTOGIMP_VERSION = "3.1"
const PHOTOGIMP_SHA256 = "bf0e1279870d40152beb3e702cf3e4e01a6892031a1ace5bc4a9b858894b584e" # released 2026-07-11
const PHOTOGIMP_URL = $"https://github.com/Diolinux/PhotoGIMP/releases/download/($PHOTOGIMP_VERSION)/PhotoGIMP-linux.zip"
# the gimp config version PhotoGIMP's release ships
const PHOTOGIMP_GIMP = "3.0"
# gimp 3.2 renamed vectors to paths and rejects a whole toolrc over one unknown tool name
export const GIMP_RENAMES = {gimp-vector-tool: gimp-path-tool, tools-vector: tools-path, gimp-vectors-list: gimp-path-list}
const GIMP_RENAMED_FILES = [toolrc shortcutsrc sessionrc]
const GIMP_THEME = "wallust"
const GIMP_DEFAULT_THEME = "/usr/share/gimp/3.0/themes/Default"
export const GIMP_SCHEMES = [dark light gray]
# the Default theme's surfaces, each stepped off the palette's background; its widgets sit a step below its windows
const GIMP_SURFACE_SHADES = {
    extreme-bg-color: 0.0, selected-color: 0.0, border-color: 0.0, edge-border-color: 0.0, widget-bg-color: 0.03
    extreme-selected-color: 0.05, strong-border-color: 0.05, bg-color: 0.08, scrollbar-trough-color: 0.08
    hover-color: 0.16, disabled-button-color: 0.16
}
# its text and line colours, as editor-roles names them
const GIMP_TEXT_ROLES = {
    fg-color: fg, dimmed-fg-color: comment, disabled-fg-color: line_number, stronger-border-color: border
    scrollbar-slider-color: line_number
}
const KRITA_SCHEMES = {light: "Krita bright", dark: "Krita dark"}

export def link [cfg: record] {
    let config = xdg config
    assert ($PHOTOGIMP_SHA256 =~ '^[0-9a-f]{64}$') $"photogimp: ($PHOTOGIMP_SHA256) is no sha256"
    assert ($PHOTOGIMP_GIMP =~ '^\d+\.\d+$') $"photogimp: gimp has no config dir ($PHOTOGIMP_GIMP)"
    assert ($FAMISTUDIO_SETTINGS_VERSION > 0) "famistudio: version 0 is a fresh install, every key would be reset"
    [
        # 0 is the system style, which the kde platform theme paints in the palette; tiled's own style ignores it
        (if (command-exists tiled) {
            ini-merge ($config | path join mapeditor.org tiled.conf) {Interface: {ApplicationStyle: "0"}}
        })
        (if (command-exists kdenlive) {
            ini-merge ($config | path join kdenliverc) {startup: {showWelcome: "false"}}
        })
        (if (command-exists famistudio) {
            let ini = $config | path join FamiStudio FamiStudio.ini
            [
                (ini-merge $ini {General: {Version: $FAMISTUDIO_SETTINGS_VERSION}} --missing-only)
                (ini-merge $ini {General: {ShowTutorial: "False"}})
                (desktop-override famistudio.desktop { desktop-set {Version: "1.5", Categories: "AudioVideo;Audio;"} })
            ]
        })
        (if (command-exists rawtherapee-cli) {
            # -v exits 255
            let version = ^rawtherapee-cli -v | complete | get stdout | parse --regex 'version (?<v>[^,]+),' | get --optional 0.v
            if $version != null {
                ini-merge ($config | path join RawTherapee options) {General: {Version: $version}}
            }
        })
        (if (command-exists kritarunner) {
            step krita-resource-db --creates (krita-data-dir | path join resourcecache.sqlite)
        })
        (if (command-exists gimp) { gimp-decls })
        (if (command-exists lmms) {
            let workdir = user-dir DOCUMENTS | path join lmms
            assert ($workdir | str starts-with "/") $"lmms: ($workdir) depends on where lmms is started"
            [
                (exec lmms-workdir [mkdir -p $workdir] --creates $workdir)
                (step lmms-paths $workdir --done=(lmms-rc | lmms-has-workdir))
            ]
        })
    ]
}

# lmms writes its whole rc on exit, so only the working dir is set.
export def lmms-rc []: nothing -> record {
    let rc = xdg config lmms lmmsrc.xml
    let doc = if ($rc | path exists) { open --raw $rc | from xml --allow-dtd } else { {tag: lmms, attributes: {}, content: []} }
    assert (($doc.content | describe) =~ '^(list|table)') $"lmms: ($rc)'s root holds no elements"
    $doc
}

# lmms's ~/lmms fallback counts as none
export def lmms-has-workdir []: record -> bool {
    let dir = $in.content | where {|e| $e.tag? == paths } | get --optional 0.attributes.workingdir | default ""
    $dir != "" and $dir != $"($nu.home-dir | path join lmms)/"
}

export def lmms-paths [workdir: string]: nothing -> nothing {
    assert ($workdir | str starts-with "/") $"lmms-paths: ($workdir) depends on where lmms is started"
    assert not ($workdir | str ends-with "/") $"lmms-paths: ($workdir) would get a second slash"
    assert ($workdir != ($nu.home-dir | path join lmms)) $"lmms-paths: ($workdir) is lmms's fallback, it would be set again at each apply"
    let rc = xdg config lmms lmmsrc.xml
    let doc = lmms-rc
    let dir = $"($workdir)/"

    let content = if ($doc.content | any {|e| $e.tag? == paths }) {
        $doc.content | each {|e| if $e.tag? == paths { $e | upsert attributes.workingdir $dir } else { $e } }
    } else {
        $doc.content | append {tag: paths, attributes: {workingdir: $dir}, content: []}
    }

    assert (($content | length) >= ($doc.content | length)) $"lmms-paths: ($rc) would lose settings"
    mkdir ($rc | path dirname)

    $"<?xml version=\"1.0\"?>\n<!DOCTYPE lmms-config-file>\n($doc | update content $content | to xml)\n" | save --force $rc
    assert (lmms-rc | lmms-has-workdir) $"lmms-paths: ($rc) names no working dir"
}

# the palette's mode, dark without one
def scheme-of [p: any]: nothing -> string {
    let scheme = if $p != null and ($p.bg | is-light) { "light" } else { "dark" }
    assert ($scheme in $KRITA_SCHEMES) $"krita: no theme for a ($scheme) palette"
    assert ($scheme in $GIMP_SCHEMES) $"gimp: no theme file for a ($scheme) palette"
    $scheme
}

# The apps painting their own interface, in the palette's mode, gimp in its colours too; each reads it when it starts.
export def theme [cfg: record, wallpaper: string] {
    let p = palette-rgb apps
    let scheme = scheme-of $p
    assert ($KRITA_SCHEMES.light != $KRITA_SCHEMES.dark) "krita: light and dark are one theme"

    [
        # aseprite's own skin, not a toolkit's
        (if (command-exists aseprite) {
            ini-merge (xdg config aseprite aseprite.ini) {theme: {selected: (if $scheme == "light" { "default" } else { "default-dark" })}}
        })
        (if (command-exists krita) { ini-merge (xdg config kritarc) {theme: {Theme: ($KRITA_SCHEMES | get $scheme)}} })
        (if (command-exists gimp) { gimp-theme $p $scheme })
    ]
}

def krita-data-dir []: nothing -> path { xdg data krita }

# Prebuilds the resource db krita's first start builds for minutes under its splash; built aside, then moved in.
export def krita-resource-db []: nothing -> nothing {
    assert ($HERE | path join scripts warm.py | path exists) "krita: no warm.py for kritarunner to run"
    assert (($KRITA_BUILD_TIMEOUT_S | into int) > 0) "krita: timeout reads 0 as no limit"
    tmp-dir-run {|tmp|
        let scratch = {XDG_DATA_HOME: ($tmp | path join data), XDG_CONFIG_HOME: ($tmp | path join config)}

        with-env ($scratch | merge {QT_QPA_PLATFORM: offscreen, PYTHONPATH: ($HERE | path join scripts)}) {
            assert ($env.XDG_DATA_HOME != ($nu.home-dir | path join .local share)) "krita: the db would be built over the live one"
            ^timeout $KRITA_BUILD_TIMEOUT_S kritarunner -s warm | ignore
        }

        let built = $tmp | path join data kritarunner

        if not ($built | path join resourcecache.sqlite | path exists) {
            error make {msg: "krita: kritarunner built no resource db"}
        }

        mkdir (krita-data-dir)
        ^cp -an $"($built)/." (krita-data-dir)
        assert (krita-data-dir | path join resourcecache.sqlite | path exists) $"krita: no resource db in (krita-data-dir)"
    }
}

def photogimp-dir []: nothing -> path { xdg cache photogimp $PHOTOGIMP_VERSION }

# gimp keeps its config per major.minor
def gimp-config []: nothing -> record {
    let release = ^gimp --version | parse --regex '(?<v>\d+\.\d+\.\d+)' | get --optional 0.v
    if $release == null { error make {msg: "gimp: gimp --version names no release"} }
    let version = $release | split row "." | first 2 | str join "."
    assert ($version =~ '^\d+\.\d+$') $"gimp: ($version) names no config dir"
    {release: $release, version: $version, dir: (xdg config GIMP $version)}
}

def gimp-decls []: nothing -> list {
    let gimp = gimp-config
    let gimprc = $gimp.dir | path join gimprc
    assert ($PHOTOGIMP_URL | str contains $"/($PHOTOGIMP_VERSION)/") $"photogimp: ($PHOTOGIMP_URL) is not release ($PHOTOGIMP_VERSION)"
    assert ($gimp.release | str starts-with $"($gimp.version).") $"gimp: ($gimp.release) does not read ($gimp.version)'s config"

    [
        (fetch-file $PHOTOGIMP_URL $PHOTOGIMP_SHA256 (photogimp-dir) --extract .)
        # once per PhotoGIMP release and gimp config dir; run before the download landed, it would copy nothing
        (step photogimp-seed $gimp.dir $gimp.version $gimp.release --requires (photogimp-dir | path join PhotoGIMP-linux)
            --key $"($PHOTOGIMP_VERSION) ($gimp.version)")
        (step gimp-welcome-seen $gimprc $gimp.release --done=(gimprc-has $gimprc (gimprc-welcome $gimp.release)))
    ]
}

# gimprc's settings are s-expressions, the top-level ones `(key value)` on a line of their own
def gimprc-line [key: string, value: string]: nothing -> string {
    assert ($key =~ '^[a-z][a-z0-9-]*$') $"gimprc: ($key) is no setting's name"
    assert ($value !~ '[\r\n()]') $"gimprc: ($key)'s value ($value) would end the expression"
    $"\(($key) ($value)\)"
}

def gimprc-has [gimprc: path, settings: record]: nothing -> bool {
    assert ($settings | is-not-empty) $"gimprc: nothing to look for in ($gimprc), it would always count as set"
    if not ($gimprc | path exists) { return false }
    let lines = open --raw $gimprc | lines
    $settings | items {|key, value| gimprc-line $key $value } | all {|line| $line in $lines }
}

# Sets each top-level setting where gimprc has it, appending the ones it lacks.
def gimprc-merge [gimprc: path, settings: record]: nothing -> nothing {
    assert (($gimprc | path basename) == gimprc) $"gimprc: ($gimprc) is not the file gimp reads"
    let raw = if ($gimprc | path exists) { open --raw $gimprc } else { "" }
    # a last line without its end would take the first appended setting
    let raw = if $raw == "" or ($raw | str ends-with "\n") { $raw } else { $"($raw)\n" }
    let text = $settings | items {|key, value| {pattern: ('(?m)^\(' + $key + ' [^\n]*\)$'), line: (gimprc-line $key $value)} }
        | reduce --fold $raw {|setting, text|
            if $text =~ $setting.pattern { $text | str replace --regex $setting.pattern $setting.line } else { $"($text)($setting.line)\n" }
        }
    mkdir ($gimprc | path dirname)
    $text | save --force $gimprc
    assert (gimprc-has $gimprc $settings) $"gimprc: ($gimprc) lacks ($settings | columns | str join ', ')"
}

# the release's config-version, else gimp takes the config for an older one's and shows the welcome dialog again
def gimprc-welcome [release: string]: nothing -> record {
    assert ($release =~ '^\d+\.\d+\.\d+$') $"gimp: ($release) is no release, the welcome dialog would come back"
    {config-version: $'"($release)"', show-welcome-dialog: no}
}

export def gimp-welcome-seen [gimprc: path, release: string]: nothing -> nothing { gimprc-merge $gimprc (gimprc-welcome $release) }

# symbolic icons take the theme's text colour, so they follow the scheme
def gimprc-theme [scheme: string]: nothing -> record {
    assert ($scheme in $GIMP_SCHEMES) $"gimp: ($scheme) is none of ($GIMP_SCHEMES | str join ', ')"
    {theme: $'"($GIMP_THEME)"', theme-color-scheme: $scheme, icon-theme: '"Default"', prefer-symbolic-icons: yes}
}

export def gimp-theme-set [gimprc: path, scheme: string]: nothing -> nothing { gimprc-merge $gimprc (gimprc-theme $scheme) }

# The Default theme's colours in the palette, as editor-roles reads it on the palette's background.
export def gimp-colors [p: record]: nothing -> record {
    let roles = $p | editor-roles $p.bg
    let doubled = $GIMP_SURFACE_SHADES | columns | where $it in $GIMP_TEXT_ROLES
    assert ($doubled | is-empty) $"gimp: ($doubled | str join ', ') is a surface and a text colour"
    assert ($GIMP_TEXT_ROLES | values | all { $in in $roles }) "gimp: a text colour names no role of editor-roles"
    assert ($GIMP_SURFACE_SHADES.widget-bg-color < $GIMP_SURFACE_SHADES.bg-color) "gimp: a widget does not sit below its window"
    assert ($GIMP_SURFACE_SHADES.hover-color > $GIMP_SURFACE_SHADES.bg-color) "gimp: a hovered control looks like its window"
    let bg = $roles.bg | hex-to-rgb
    $GIMP_SURFACE_SHADES | update cells {|amount| $bg | shade $amount | rgb-to-hex --prefix "#" }
    | merge ($GIMP_TEXT_ROLES | update cells {|role| $roles | get $role })
}

# One scheme of the theme: the Default theme's, its colours redefined.
export def gimp-css [scheme: string, colors: record]: nothing -> string {
    assert ($scheme in $GIMP_SCHEMES) $"gimp: the Default theme has no scheme ($scheme)"
    assert ($colors | values | all { $in =~ '^#[0-9A-Fa-f]{6}$' }) $"gimp: a colour of the ($scheme) theme is not #rrggbb"
    let css = $colors | items {|name, color| $"@define-color ($name) ($color);" }
        | prepend $"@import url\(\"file://($GIMP_DEFAULT_THEME)/gimp-($scheme).css\"\);" | str join "\n" | $"($in)\n"
    assert ($css | str starts-with "@import") "gimp: gtk ignores an import behind another rule"
    $css
}

# The palette's scheme in its colours, the others as Default has them; read when gimp starts.
def gimp-theme [p: any, scheme: string]: nothing -> list<record> {
    let gimp = gimp-config
    let gimprc = $gimp.dir | path join gimprc
    let colors = if $p == null { {} } else { gimp-colors $p }
    assert ($scheme in $GIMP_SCHEMES) $"gimp: no file would carry the palette, ($scheme) is none of ($GIMP_SCHEMES | str join ', ')"
    assert ($GIMP_THEME != ($GIMP_DEFAULT_THEME | path basename)) $"gimp: ($GIMP_THEME) hides the theme it imports"

    $GIMP_SCHEMES | each {|variant|
        let css = gimp-css $variant (if $variant == $scheme { $colors } else { {} })
        file-text ($gimp.dir | path join themes $GIMP_THEME $"gimp-($variant).css") $css --generated
    } | append (step gimp-theme-set $gimprc $scheme --done=(gimprc-has $gimprc (gimprc-theme $scheme)))
}

def gimp-config-migrate [dir: path]: nothing -> nothing {
    assert ($GIMP_RENAMES | values | all { $in not-in $GIMP_RENAMES }) "gimp: a new tool name is an old one too, the renames would chain"
    assert ($GIMP_RENAMES | values | uniq | length | $in == ($GIMP_RENAMES | columns | length)) "gimp: two tools become one"
    for file in ($GIMP_RENAMED_FILES | each {|f| $dir | path join $f } | where ($it | path exists)) {
        $GIMP_RENAMES | items {|old, new| {old: $'"($old)"', new: $'"($new)"'} }
        | reduce --fold (open --raw $file) {|r, text| $text | str replace --all $r.old $r.new } | save --force $file
        let old = open --raw $file | do { let text = $in; $GIMP_RENAMES | columns | where {|name| $text | str contains $'"($name)"' } }
        assert ($old | is-empty) $"gimp: ($file) still names ($old | str join ', '), gimp would reject all of it"
    }
}

# only the gimp config (the release's .desktop runs the flatpak); PhotoGIMP's gimprc turns the welcome dialog back on
export def photogimp-seed [config: path, version: string, release: string]: nothing -> nothing {
    let src = photogimp-dir | path join PhotoGIMP-linux .config GIMP $PHOTOGIMP_GIMP
    assert ($config | str starts-with "/") $"photogimp: ($config) depends on the directory this runs in"
    assert not ($config | str starts-with (photogimp-dir)) $"photogimp: ($config) is the download itself"
    assert ($release | str starts-with $"($version).") $"photogimp: gimp ($release) does not read ($version)'s config"
    if $version != $PHOTOGIMP_GIMP { gimp-config-migrate $src }
    let files = glob ($src | path join **/*) --no-dir
    if ($files | is-empty) { error make {msg: $"photogimp: release ($PHOTOGIMP_VERSION) has nothing in ($src)"} }

    for file in $files {
        let dest = $config | path join ($file | path relative-to $src)

        if ($dest | path exists) and (open --raw $dest | hash sha256) != (open --raw $file | hash sha256) {
            preserve-aside $dest | ignore
        }

        mkdir ($dest | path dirname)
        cp --force $file $dest
        assert ($dest | path exists) $"photogimp: ($dest) was not copied"
    }

    # its gimprc replaced the one dot keeps
    gimprc-merge ($config | path join gimprc) (gimprc-welcome $release | merge (gimprc-theme (scheme-of (palette-rgb apps))))
}
