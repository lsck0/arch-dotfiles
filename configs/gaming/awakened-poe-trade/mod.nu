use module.nu *
use ../steam/scripts/steam-launch-options.nu [steam-root]

# points the overlay at Steam's PoE log and Proton config; its own config exists only after a first start
export const meta = {volatile: true, packages: {pacman: [awakened-poe-trade-bin]}}

const DESKTOP = "awakened-poe-trade.desktop"

export def link [cfg: record] {
    # the package keeps the AppImage's Exec=AppRun, which is not on PATH: gtk-launch and the launcher refuse the entry
    let launcher = desktop-override $DESKTOP { desktop-set {Exec: "awakened-poe-trade %U"} }
    let steam = steam-root | path join steamapps
    let config = xdg config awakened-poe-trade apt-data config.json
    if not ($config | path exists) { return $launcher }
    let edits = [
        [clientLog ($steam | path join common "Path of Exile" logs Client.txt)]
        [gameConfig ($steam | path join compatdata 238960 pfx drive_c users steamuser Documents "My Games" "Path of Exile" production_Config.ini)]
    ] | where { $in.1 | path exists } | each { json-set [$in.0] $in.1 }
    if ($edits | is-empty) { $launcher } else { $launcher | append (json-merge $config $edits) }
}
