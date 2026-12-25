use module.nu *
use std/assert

export const meta = {
    reads: [desktop/hyprland]
    packages: {
        pacman: [
            ani-cli-git bleachbit bluetui chawan feather-wallet-bin filezilla font-manager gearlever geogebra-6-bin
            gnome-calculator gnome-calendar gnome-maps gnome-text-editor hollywood josm kleopatra libinput-tools
            linecast localsend logseq-desktop-bin lynx metadata-cleaner minder mov-cli mpg123 nemo gvfs okular
            onlyoffice-bin piper proton-authenticator-bin proton-pass-bin proton-vpn-qt-app snapshot sowon-git
            stirling-pdf-bin tlpui torbrowser-launcher waypipe wev wine-gecko wine-mono wine-staging xorg-xeyes
            yubico-authenticator-bin zenity
            # gearlever's AppImages, the tk of the idle and gitk wrappers below
            libappimage tk
            # dictate types with wtype; whisper-cpp and its model come from programming/nvim, which applies after desktop
            wtype
        ]
        flatpak: {org.remmina.Remmina: b2a4f56c9b3ee7020266692e4fee0cf600ce5bc6c66acb65307a5c3033f7efc2} # built 2026-11-21
    }
}

export const options = {
    dictation_language: {
        type: string
        default: auto
        doc: "Language of SUPER+ALT+v and nvim's <M-v> dictation, a whisper code such as en or de, or auto to detect it"
        label: "Dictation language"
        scope: user
        # whisper's codes are two letters, a few three (haw, yue)
        pattern: '^(auto|[a-z]{2,3})$'
    }
}

const SHOWN = [org.kde.knetattach org.kde.bluedevilwizard org.kde.plasma.printqueue]
const KDE_ONLY = [systemsettings org.kde.plasma.emojier]
# uuctl wants a dmenu-like menu tool, and quickshell is the launcher; kdesystemsettings repeats systemsettings
const HIDDEN = [appimagetool byobu uuctl kdesystemsettings]
const PROTON_AUTH_SYSTEM = "/usr/share/applications/Proton Authenticator.desktop"
# newt's tuis (nmtui, whiptail) in the terminal's own palette and background, not newt's blue and beige; the names are
# the terminal's sixteen colours, which wallust sets
const NEWT_COLORS = [
    "root=white,default" "border=blue,default" "window=white,default" "shadow=default,default"
    "title=brightblue,default" "button=black,blue" "actbutton=black,brightblue" "compactbutton=white,default"
    "checkbox=white,default" "actcheckbox=black,blue" "entry=white,default" "disentry=gray,default"
    "label=white,default" "listbox=white,default" "actlistbox=black,blue" "sellistbox=brightblue,default"
    "actsellistbox=black,blue" "textbox=white,default" "acttextbox=black,blue" "emptyscale=,gray" "fullscale=,blue"
    "helpline=black,blue" "roottext=white,default"
]
# need KWin: shown in the plasma session only
const KWIN_ONLY = [org.kde.spectacle]
# stirling-pdf's own default is caido's too
const CAIDO_PORT = 8080
const STIRLING_PORT = 8090
const APPS = "config/apps.nuon"
const APP_KEYS = [id name comment icon categories exec tryexec]

# filezilla nags until a greeting version is stored and rewrites the file on exit, so it is seeded only once
const FILEZILLA_XML = "filezilla/filezilla.xml"

export def filezilla-seed [file: path]: nothing -> nothing {
    if ($file | path exists) { return }
    let version = package-version filezilla
    if $version == null { return }

    mkdir ($file | path dirname)
    let seed = [
        '<?xml version="1.0" encoding="UTF-8"?>'
        $'<FileZilla3 version="($version)" platform="*nix">'
        '  <Settings>'
        $'    <Setting name="Greeting version">($version)</Setting>'
        '  </Settings>'
        '</FileZilla3>'
    ] | to text
    assert equal ($seed | from xml | get tag) FileZilla3 "filezilla-seed: the seed's root element"
    $seed | save $file
}

# onlyoffice keeps its interface scale and gpu choice as flat <key>value</key> pairs in this file, rewritten by its
# settings dialog; it turns graphics acceleration off by default, which makes its editor lag at 4k
const ONLYOFFICE_SETTINGS = "onlyoffice/desktopeditors/data/settings.xml"

def onlyoffice-settings-values [scale: int]: nothing -> record {
    assert ($scale >= 1) $"onlyoffice-settings-values: a scale of ($scale) hides the interface"
    {force-scale: ($scale | into string), system-scale: "0", disable-gpu: "0"}
}

export def onlyoffice-settings [file: path, scale: string]: nothing -> nothing {
    let text = if ($file | path exists) { open --raw $file } else { "<Settings></Settings>" }
    let values = onlyoffice-settings-values ($scale | into int)
    assert ($values | values | all { $in =~ '^\d+$' }) "onlyoffice-settings: a value str replace would read as a group"

    let out = $values | transpose key value | reduce --fold $text {|pair, acc|
        let tag = $"<($pair.key)>($pair.value)</($pair.key)>"
        if ($acc | str contains $"<($pair.key)>") {
            $acc | str replace --regex $"<($pair.key)>[^<]*</($pair.key)>" $tag
        } else {
            $acc | str replace "</Settings>" $"($tag)</Settings>"
        }
    }

    mkdir ($file | path dirname)
    $out | save --force $file
}

def onlyoffice-settings-step [scale: int]: nothing -> record {
    let file = xdg data $ONLYOFFICE_SETTINGS
    let text = if ($file | path exists) { open --raw $file } else { "" }
    let done = onlyoffice-settings-values $scale | transpose key value
        | all {|pair| $text | str contains $"<($pair.key)>($pair.value)</($pair.key)>" }

    step onlyoffice-settings $file ($scale | into string) --done=$done
}

# josm defaults to metal on linux and ignores swing.defaultlaf: gtk's laf draws it in the wallust gtk theme. It rewrites
# the file on exit, keeping a non-default tag
const JOSM_PREFS = "JOSM/preferences.xml"
const SWING_GTK_LAF = "com.sun.java.swing.plaf.gtk.GTKLookAndFeel"
const JOSM_PREFS_EMPTY = '<?xml version="1.0" encoding="UTF-8"?>
<preferences xmlns="http://josm.openstreetmap.de/preferences-1.0">
</preferences>
'

export def josm-laf [file: path, laf: string]: nothing -> nothing {
    # it lands in an XML attribute and in a regex replacement, where $ names a group
    assert ($laf =~ '^[\w.]+$') $"josm-laf: ($laf) is no java class name"
    let text = if ($file | path exists) { open --raw $file } else { $JOSM_PREFS_EMPTY }
    let tag = $"<tag key='laf' value='($laf)'/>"

    let out = if $text =~ "<tag key='laf' " {
        $text | str replace --regex "<tag key='laf' value='[^']*'/>" $tag
    } else {
        $text | str replace "</preferences>" $"  ($tag)\n</preferences>"
    }

    mkdir ($file | path dirname)
    $out | save --force $file
}

def josm-laf-step []: nothing -> oneof<record, nothing> {
    if (which josm | is-empty) { return null }

    let file = xdg config $JOSM_PREFS
    let done = ($file | path exists) and (open --raw $file | str contains $"<tag key='laf' value='($SWING_GTK_LAF)'/>")

    step josm-laf $file $SWING_GTK_LAF --done=$done
}

# the default prefix behind winecfg and the wine launchers; its win32 ui draws 1:1 on xwayland's unscaled surface
const WINE_REGISTRY = ".wine/user.reg"
const WINE_DESKTOP_KEY = 'HKCU\Control Panel\Desktop'
const WINE_DESKTOP_SECTION = '[Control Panel\\Desktop] '
const WINE_DPI_BASE = 96

export def wine-dpi [dpi: string]: nothing -> nothing {
    assert (($dpi | into int) >= $WINE_DPI_BASE) $"wine-dpi: ($dpi) is under wine's own ($WINE_DPI_BASE)"
    assert equal (($dpi | into int) mod $WINE_DPI_BASE) 0 $"wine-dpi: ($dpi) is no whole scale"
    with-env {WINEDEBUG: "-all"} { ^wine reg add $WINE_DESKTOP_KEY /v LogPixels /t REG_DWORD /d $dpi /f }
}

# wine creates the prefix on its first run; until then there is nothing to set
def wine-dpi-step [scale: int]: nothing -> oneof<record, nothing> {
    let registry = $nu.home-dir | path join $WINE_REGISTRY
    if not ($registry | path exists) { return null }

    let dpi = $WINE_DPI_BASE * $scale
    let dword = $dpi | format number | get lowerhex | str replace "0x" "" | fill --alignment right --character "0" --width 8
    assert equal ($dword | str length) 8 $"wine-dpi-step: ($dword) is no dword as user.reg writes it"
    let done = open --raw $registry | split row "\n\n" | where ($it | str starts-with $WINE_DESKTOP_SECTION)
        | any { str contains $'"LogPixels"=dword:($dword)' }

    step wine-dpi ($dpi | into string) --done=$done
}

def line-drop [pattern: string]: string -> string {
    let text = $in
    assert ($pattern =~ '^\^.*\$$') $"line-drop: ($pattern) would drop lines that only contain it"
    $text | lines | where $it !~ $pattern | to text
}

# An apps.nuon row as a launcher entry with each @key@ replaced by its value; a ConsoleOnly app runs in a terminal.
def app-entry [app: record, values: record]: nothing -> string {
    let unknown = $app | columns | where $it not-in $APP_KEYS
    assert ($unknown | is-empty) $"app-entry ($app.id): no key ($unknown | str join ', ')"
    # uwsm refuses an entry id with a space
    assert ($app.id =~ '^[\w.-]+$') $"app-entry: ($app.id) is no desktop entry id"
    # a TryExec that names no program hides the entry without a word
    assert (($app.tryexec? | default $app.id) !~ '\s') $"app-entry ($app.id): TryExec takes a program, not a command line"
    let sudo = $app.exec? | default "" | str contains "-- sudo "
    assert (not $sudo or "ConsoleOnly" in $app.categories) $"app-entry ($app.id): sudo has no terminal to ask in"
    assert equal ($app.categories | uniq) $app.categories $"app-entry ($app.id): a category twice"

    let text = [
        "[Desktop Entry]"
        "Type=Application"
        $"Name=($app.name? | default $app.id)"
        $"Comment=($app.comment)"
        $"TryExec=($app.tryexec? | default $app.id)"
        $"Exec=($app.exec? | default $app.id)"
        $"Icon=($app.icon)"
        $"Terminal=("ConsoleOnly" in $app.categories)"
        $"Categories=($app.categories | str join ';');"
    ]
    let entry = $text | to text | text-render $values

    assert equal ($entry | lines | length) ($text | length) $"app-entry ($app.id): a value broke its line"
    assert ($entry !~ '@[A-Z_]+@') $"app-entry ($app.id): a placeholder no value fills"
    $entry
}

# feather's wallet dir is only pointed at, never created: a dir made before syncthing delivers it would collide
def feather-settings []: nothing -> record {
    let p = palette-load
    assert ($p == null or $p.light in ["0" "1"]) $"feather-settings: the palette's light flag is ($p.light?)"
    json-merge (xdg config feather settings.json) [
        (json-set [walletDirectory] ($nu.home-dir | path join sync monero))
        # its bundled qt loads no platform theme, so native is fusion light; its own skins follow the palette's dark or light
        (json-set [skin] (if $p != null and $p.light == "1" { "Breeze/Light" } else { "Breeze/Dark" }))
    ]
}

export def link [cfg: record] {
    let apps = xdg data applications
    # Exec needs the absolute path, ~/.local/bin is not on every session's PATH
    let bin = $nu.home-dir | path join .local bin
    let filezilla = xdg config $FILEZILLA_XML
    let values = {HOME: $nu.home-dir, BIN: $bin, DOTFILES: $env.DOTFILES, STIRLING_PORT: $STIRLING_PORT}
    let rows = open $APPS
    let scale = xwayland-scale-for $cfg

    assert equal ($rows.id | uniq --repeated) [] "applications: two apps.nuon rows write one entry"
    assert ($SHOWN | all { $in not-in $HIDDEN }) "applications: an entry both shown and hidden"
    assert ($KDE_ONLY | all { $in not-in $KWIN_ONLY }) "applications: an entry freed from KDE and bound to KWin"
    let overridden = $SHOWN ++ $KDE_ONLY ++ $HIDDEN ++ $KWIN_ONLY
    assert equal ($overridden | uniq --repeated) [] "applications: two overrides of one system entry"
    assert ($rows.id | all { $in not-in $overridden }) "applications: an apps.nuon row over an overridden entry"
    assert ("proton-authenticator" not-in $rows.id) "applications: an apps.nuon row over proton's moved entry"
    assert ($STIRLING_PORT != $CAIDO_PORT) $"applications: stirling-pdf and caido both on ($CAIDO_PORT)"
    assert ($NEWT_COLORS | all { $in =~ '^[a-z]+=[a-z]*,[a-z]+$' }) "applications: newt reads name=foreground,background"
    let newt_names = $NEWT_COLORS | each { split row "=" | first }
    assert equal ($newt_names | uniq --repeated) [] "applications: a newt colour set twice"
    for name in ($values | columns) {
        assert (open --raw $APPS | str contains $"@($name)@") $"applications: no apps.nuon row takes ($name)"
    }

    [
        (link-commands scripts/desktop-run.nu scripts/hollywood-run.nu scripts/dictate.nu)
        # read by dictate.nu on every transcription
        (file-text (xdg config dotfiles dictation-language) $"($cfg.dictation_language)\n" --generated)
        (file-text (xdg config environment.d newt.conf) $"NEWT_COLORS=($NEWT_COLORS | str join ':')\n")
        # tk takes its scale from the x screen's 96 dpi and ignores GDK_SCALE: these wrappers scale it at start
        (if ("/usr/bin/idle" | path exists) { link-commands scripts/idle.py })
        (if ("/usr/bin/gitk" | path exists) { link-commands scripts/gitk.tcl })
        ($rows | each {|app| file-text ($apps | path join $"($app.id).desktop") (app-entry $app $values) })
        ($SHOWN | each {|id| desktop-override $"($id).desktop" { desktop-set {NoDisplay: false} } })
        ($KDE_ONLY | each {|id| desktop-override $"($id).desktop" { line-drop '^OnlyShowIn=KDE;$' } })
        ($HIDDEN | each {|id| desktop-override $"($id).desktop" { desktop-set {NoDisplay: true} } })
        ($KWIN_ONLY | each {|id| desktop-override $"($id).desktop" { desktop-set {NotShowIn: "Hyprland;"} } })
        (desktop-override wayvr.desktop {
            desktop-set {Terminal: false} | str replace --regex '(?m)^Exec=wayvr$' $"Exec=($bin)/desktop-run --notify -- wayvr"
        })
        # the portal refuses its import's *.json filter, which has an empty name: gtk's own chooser takes it. The package's
        # id has a space, which uwsm refuses with an error toast at every launch: the entry moves to a valid id
        (if ($PROTON_AUTH_SYSTEM | path exists) {[
            (file-text ($apps | path join proton-authenticator.desktop) (open --raw $PROTON_AUTH_SYSTEM
                | str replace --regex '(?m)^Exec=env ' 'Exec=env GTK_USE_PORTAL=0 '))
            (desktop-override "Proton Authenticator.desktop" { desktop-set {Hidden: true} })
        ]})
        (step filezilla-seed $filezilla --creates $filezilla)
        # its own title bar draws a frame and shadow inside the tile
        (ini-merge (xdg config onlyoffice DesktopEditors.conf) {General: {titlebar: "system"}})
        # qt5 under xwayland sees scale 1 (force_zero_scaling) and ignores GDK_SCALE: its ui scale is forced, its gpu on
        (onlyoffice-settings-step $scale)
        (wine-dpi-step $scale)
        (josm-laf-step)
        # each jdk's jconsole (programming/toolchains) draws metal too; the -J flag reaches its jvm
        (glob "/usr/share/applications/jconsole-*.desktop" | each {|entry|
            desktop-override ($entry | path basename) {
                str replace --regex '(?m)^(Exec=\S*/jconsole)$' $"${1} -J-Dswing.defaultlaf=($SWING_GTK_LAF)"
            }
        })
        # singular's entry points at an icon under its docs, which it installs to /usr/share/icons instead. Its manual
        # is a Type=Link to an unsubstituted @DOC_DIR@, which KService warns about unless it is Hidden; base/pacman's
        # NoExtract keeps it off a fresh install, where this override declares nothing. An upgrade leaves an existing
        # copy in place
        (desktop-override Singular.desktop { desktop-set {Icon: /usr/share/icons/Singular.png} })
        (desktop-override Singular-manual.desktop { desktop-set {Hidden: true} })
        # wine's menu builder makes every prefix's file handlers this user's defaults; prefixes here are throwaway
        (file-text (xdg config environment.d wine.conf) "WINEDLLOVERRIDES=winemenubuilder.exe=d\n")
        (feather-settings)
    ]
}

export def theme [cfg: record, wallpaper: string] {
    [(feather-settings)]
}
