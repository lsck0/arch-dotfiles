use module.nu *
use std/assert

export const meta = {reads: [desktop/hyprland], packages: {pacman: [jdownloader2]}}

const SETTINGS = {
    # the package is a bootstrap: core and hoster plugins come only from JD's updater, so it checks and offers
    "org.jdownloader.updatev2.UpdateSettings.json": {autoupdatecheckenabled: true, installupdatesonexitenabled: false}
    "org.jdownloader.jdserv.stats.StatsManagerConfigV2.json": {enabled: false}
    # awt SystemTray needs an xembed tray hyprland lacks; freshinstall false keeps JD from re-applying defaults
    "org.jdownloader.gui.jdtrayicon.TrayExtension.json": {enabled: false, freshinstall: false}
}
const GUI_SETTINGS = "org.jdownloader.settings.GraphicalUserInterfaceSettings.json"
# JD's own FlatLaf looks, read at its next start; its Synthetica default follows neither dark nor light
const LOOK_AND_FEEL = {light: "FLATLAF_LIGHT", dark: "FLATLAF_DARK"}

def settings-dir []: nothing -> path {
    # JD reads <class>.json of its cfg dir and ignores any other name
    let files = $SETTINGS | columns | append $GUI_SETTINGS
    assert ($files | all { $in =~ '^org\.jdownloader\.[\w.]+\.json$' }) "jdownloader: a settings file JD never reads"
    assert ($SETTINGS | values | all { is-not-empty }) "jdownloader: a settings file with nothing to set"
    $nu.home-dir | path join .jd cfg
}

def gui-settings []: nothing -> record {
    let p = palette-load
    assert ($p == null or $p.light in ["0" "1"]) $"jdownloader: the palette's light flag is ($p.light?)"
    assert ($LOOK_AND_FEEL.light != $LOOK_AND_FEEL.dark) "jdownloader: one look for both"
    let theme = if $p != null and $p.light == "1" { $LOOK_AND_FEEL.light } else { $LOOK_AND_FEEL.dark }
    json-merge (settings-dir | path join $GUI_SETTINGS) {bannerenabled: false, specialdealsenabled: false, lookandfeeltheme: $theme}
}

export def link [cfg: record] {
    let scale = xwayland-scale-for $cfg
    assert ($scale >= 1) $"jdownloader: java ignores a uiScale of ($scale)"
    # link and theme both write it: declared twice in one verb, the later record would drop the other's keys
    assert ($GUI_SETTINGS not-in $SETTINGS) "jdownloader: the GUI's settings file declared twice"
    let java = {JDK_JAVA_OPTIONS: $"-Dsun.java2d.uiScale=($scale)"}
    assert ($java.JDK_JAVA_OPTIONS !~ '\s') "jdownloader: a blank splits the Exec line's env"
    let dir = settings-dir

    [
        ([jdownloader.desktop jd-containers.desktop] | each { desktop-exec $in JDownloader --env-vars $java })
        ($SETTINGS | items {|file, keys| json-merge ($dir | path join $file) $keys })
        (gui-settings)
    ]
}

export def theme [cfg: record, wallpaper: string] {
    let gui = gui-settings
    assert equal ($gui.target | path basename) $GUI_SETTINGS "jdownloader: a theme switch writes another settings file"
    [$gui]
}
