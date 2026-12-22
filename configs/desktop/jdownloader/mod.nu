use module.nu *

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

def settings-dir []: nothing -> path { $nu.home-dir | path join .jd cfg }

def gui-settings []: nothing -> record {
    let p = palette-load
    let theme = if $p != null and $p.light == "1" { $LOOK_AND_FEEL.light } else { $LOOK_AND_FEEL.dark }
    json-merge (settings-dir | path join $GUI_SETTINGS) {bannerenabled: false, specialdealsenabled: false, lookandfeeltheme: $theme}
}

export def link [cfg: record] {
    let java = {JDK_JAVA_OPTIONS: $"-Dsun.java2d.uiScale=(xwayland-scale-for $cfg)"}
    let dir = settings-dir

    [
        ([jdownloader.desktop jd-containers.desktop] | each { desktop-exec $in JDownloader --env-vars $java })
        ($SETTINGS | items {|file, keys| json-merge ($dir | path join $file) $keys })
        (gui-settings)
    ]
}

export def theme [cfg: record, wallpaper: string] {
    [(gui-settings)]
}
