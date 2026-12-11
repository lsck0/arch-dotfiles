use module.nu *
use ../../base/xdg/mod.nu [user-dir]
use preserve.nu [preserve-aside]

export const meta = {
    packages: {
        pacman: [
            aseprite cava converseen drawy famistudio-bin feh gimp giflib gifsicle gpu-screen-recorder handbrake kdenlive
            krita kseexpr lmms lorien-bin rawtherapee sfxr-qt-bin sox tiled xdg-user-dirs xournalpp
        ]
    }
}

const HERE = path self .
# without it famistudio takes the file for a fresh install and resets every key
const FAMISTUDIO_SETTINGS_VERSION = 11
const KRITA_BUILD_TIMEOUT_S = "900"
const PHOTOGIMP_VERSION = "3.1"
const PHOTOGIMP_SHA256 = "bf0e1279870d40152beb3e702cf3e4e01a6892031a1ace5bc4a9b858894b584e" # released 2026-07-11
const PHOTOGIMP_URL = $"https://github.com/Diolinux/PhotoGIMP/releases/download/($PHOTOGIMP_VERSION)/PhotoGIMP-linux.zip"
# the gimp config version PhotoGIMP's release ships
const PHOTOGIMP_GIMP = "3.0"
# gimp 3.2 renamed vectors to paths and rejects a whole toolrc over one unknown tool name
const GIMP_RENAMES = {gimp-vector-tool: gimp-path-tool, tools-vector: tools-path, gimp-vectors-list: gimp-path-list}
const GIMP_RENAMED_FILES = [toolrc shortcutsrc sessionrc]
const GIMP_WELCOME_OFF = "(show-welcome-dialog no)"

export def link [cfg: record] {
    let config = xdg config
    [
        # aseprite's own skin, not a toolkit's: its built-in dark one sits with the desktop
        (if (which aseprite | is-not-empty) {
            ini-merge ($config | path join aseprite aseprite.ini) {theme: {selected: "default-dark"}}
        })
        # 0 is the system style, which the kde platform theme paints in the palette; tiled's own style ignores it
        (if (which tiled | is-not-empty) {
            ini-merge ($config | path join mapeditor.org tiled.conf) {Interface: {ApplicationStyle: "0"}}
        })
        (if (which kdenlive | is-not-empty) {
            ini-merge ($config | path join kdenliverc) {startup: {showWelcome: "false"}}
        })
        (if (which famistudio | is-not-empty) {
            let ini = $config | path join FamiStudio FamiStudio.ini
            [
                (ini-merge $ini {General: {Version: $FAMISTUDIO_SETTINGS_VERSION}} --missing-only)
                (ini-merge $ini {General: {ShowTutorial: "False"}})
                (desktop-override famistudio.desktop {
                    desktop-set {Version: "1.5", Categories: "AudioVideo;Audio;"}
                })
            ]
        })
        (if (which rawtherapee-cli | is-not-empty) {
            # -v exits 255
            let version = ^rawtherapee-cli -v | complete | get stdout | parse --regex 'version (?<v>[^,]+),' | get --optional 0.v
            if $version != null {
                ini-merge ($config | path join RawTherapee options) {General: {Version: $version}}
            }
        })
        (if (which kritarunner | is-not-empty) {
            step krita-resource-db --creates (krita-data-dir | path join resourcecache.sqlite)
        })
        (if (which gimp | is-not-empty) { gimp-decls })
        (if (which lmms | is-not-empty) {
            let workdir = user-dir DOCUMENTS | path join lmms
            [
                (exec lmms-workdir [mkdir -p $workdir] --creates $workdir)
                (step lmms-paths $workdir --done=(lmms-rc | lmms-has-workdir))
            ]
        })
    ]
}

# lmms writes its whole rc on exit, so only the working dir is set; lmms's ~/lmms fallback counts as none.
def lmms-rc []: nothing -> record {
    let rc = xdg config lmms lmmsrc.xml
    if ($rc | path exists) { open --raw $rc | from xml --allow-dtd } else { {tag: lmms, attributes: {}, content: []} }
}

def lmms-fallback []: nothing -> string { $"($nu.home-dir | path join lmms)/" }

def lmms-rc-workdir []: record -> string {
    get content | where {|e| $e.tag? == paths } | get --optional 0.attributes.workingdir | default ""
}

def lmms-has-workdir []: record -> bool {
    let dir = $in | lmms-rc-workdir
    $dir != "" and $dir != (lmms-fallback)
}

export def lmms-paths [workdir: string]: nothing -> nothing {
    let rc = xdg config lmms lmmsrc.xml
    let doc = lmms-rc
    let dir = $"($workdir)/"

    let content = if ($doc.content | any {|e| $e.tag? == paths }) {
        $doc.content | each {|e| if $e.tag? == paths { $e | upsert attributes.workingdir $dir } else { $e } }
    } else {
        $doc.content | append {tag: paths, attributes: {workingdir: $dir}, content: []}
    }

    # the fallback lmms made, or an earlier run did before user-dirs.dirs landed, goes once empty
    let fallback = lmms-fallback | str trim --right --char "/"

    if ($doc | lmms-rc-workdir) == (lmms-fallback) and ($fallback | path exists) and (ls --all $fallback | is-empty) {
        rm $fallback
    }

    mkdir ($rc | path dirname)

    $"<?xml version=\"1.0\"?>\n<!DOCTYPE lmms-config-file>\n($doc | update content $content | to xml)\n" | save --force $rc
}

def krita-data-dir []: nothing -> path {
    xdg data krita
}

# Prebuilds the resource db krita's first start builds for minutes under its splash; built aside, then moved in.
export def krita-resource-db []: nothing -> nothing {
    let tmp = mktemp --directory
    let scratch = {XDG_DATA_HOME: ($tmp | path join data), XDG_CONFIG_HOME: ($tmp | path join config)}

    try {
        with-env ($scratch | merge {QT_QPA_PLATFORM: offscreen, PYTHONPATH: ($HERE | path join scripts)}) {
            ^timeout $KRITA_BUILD_TIMEOUT_S kritarunner -s warm | ignore
        }

        let built = $tmp | path join data kritarunner

        if not ($built | path join resourcecache.sqlite | path exists) {
            error make {msg: "krita: kritarunner built no resource db"}
        }

        mkdir (krita-data-dir)
        ^cp -an $"($built)/." (krita-data-dir)
        rm --recursive $tmp
    } catch {|e| rm --recursive --force $tmp; error make $e }
}

def photogimp-dir []: nothing -> path {
    xdg cache photogimp $PHOTOGIMP_VERSION
}

def gimp-decls []: nothing -> list {
    let release = ^gimp --version | parse --regex '(?<v>\d+\.\d+\.\d+)' | get 0.v
    let version = $release | split row "." | first 2 | str join "."
    let config = xdg config GIMP $version

    [
        (fetch-file $PHOTOGIMP_URL $PHOTOGIMP_SHA256 (photogimp-dir) --extract .)
        # once per PhotoGIMP release and gimp config dir; run before the download landed, it would copy nothing
        (step photogimp-seed $config $version $release --requires (photogimp-dir | path join PhotoGIMP-linux)
            --key $"($PHOTOGIMP_VERSION) ($version)")
        (step gimp-welcome-seen $config $release --done=(gimp-welcome-seen-done $config $release))
    ]
}

def gimp-welcome-seen-done [config: path, release: string]: nothing -> bool {
    let gimprc = $config | path join gimprc
    if not ($gimprc | path exists) { return false }
    let text = open --raw $gimprc
    ($text | str contains $GIMP_WELCOME_OFF) and ($text | str contains $"\(config-version \"($release)\"\)")
}

export def gimp-welcome-seen [config: path, release: string]: nothing -> nothing {
    let gimprc = $config | path join gimprc
    let raw = if ($gimprc | path exists) { open --raw $gimprc } else { "" }

    let versioned = if ($raw | str contains "(config-version ") {
        $raw | str replace --regex '\(config-version "[^"]*"\)' $"\(config-version \"($release)\"\)"
    } else {
        $"($raw)\(config-version \"($release)\"\)\n"
    }

    let text = if ($versioned | str contains $GIMP_WELCOME_OFF) { $versioned } else {
        $versioned | str replace --regex '\(show-welcome-dialog [a-z]+\)\n?' "" | $"($in)($GIMP_WELCOME_OFF)\n"
    }

    $text | save --force $gimprc
}

def gimp-config-migrate [dir: path]: nothing -> nothing {
    for file in ($GIMP_RENAMED_FILES | each {|f| $dir | path join $f } | where ($it | path exists)) {
        $GIMP_RENAMES | items {|old, new| {old: $'"($old)"', new: $'"($new)"'} }
        | reduce --fold (open --raw $file) {|r, text| $text | str replace --all $r.old $r.new } | save --force $file
    }
}

# only the gimp config (the release's .desktop runs the flatpak); PhotoGIMP's gimprc turns the welcome dialog back on
export def photogimp-seed [config: path, version: string, release: string]: nothing -> nothing {
    let src = photogimp-dir | path join PhotoGIMP-linux .config GIMP $PHOTOGIMP_GIMP
    if $version != $PHOTOGIMP_GIMP { gimp-config-migrate $src }

    for file in (glob ($src | path join **/*) --no-dir) {
        let dest = $config | path join ($file | path relative-to $src)

        if ($dest | path exists) and (open --raw $dest | hash sha256) != (open --raw $file | hash sha256) {
            preserve-aside $dest | ignore
        }

        mkdir ($dest | path dirname)
        cp --force $file $dest
    }

    gimp-welcome-seen $config $release
}
