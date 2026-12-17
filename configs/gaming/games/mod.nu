use module.nu *
use ../steam/scripts/steam-launch-options.nu [steam-root]

# volatile: links into ~/sync depend on what syncthing and the launcher created since, and awakened-poe-trade's config
# exists only after its first start
export const meta = {
    volatile: true
    packages: {
        pacman: [
            # launchers and games; exiled-exchange-2-bin is its own pkgbuild (mirror/pkgbuilds) around the AppImage
            awakened-poe-trade-bin curseforge exiled-exchange-2-bin heroic-games-launcher-bin kpat lua51-luautf8
            minecraft-launcher nethack path-of-building-community-git r2modman-bin rcon-cli vintagestory
            # vintagestory needs .NET 10, which dotnet-runtime left behind for 11
            dotnet-runtime-10.0
            # emulators
            melonds mgba-qt retroarch
            # vr
            opencomposite-git wayvr-bin wivrn-server
            # runtime: proton, vkd3d and vulkan tooling
            gamescope glslang lib32-vkd3d proton-cachyos-slr protontricks shaderc spirv-tools vkd3d vulkan-tools
            vulkan-validation-layers
        ]
    }
}

const PROTON_GE_VERSION = "GE-Proton11-14"
const PROTON_GE_SHA256 = "26bcea3324b68dee68bf6b9b005f4425cdb9c29872e126d790df5abfebe332a8" # released 2026-11-23
const OVERLAY_URL = "https://github.com/thaylorz/proton-ge-custom/releases/download/proton-layered-overlay-v1/Proton-LayeredOverlay.tar.gz"
const OVERLAY_SHA256 = "ba515bf1fa6e7f9634cb894640f21f0359dc7435c3a5ce458a37087ed6c3a4d7" # released 2026-06-09
const OVERLAY_DIR = "Proton-LayeredOverlay"
const AWAKENED_DESKTOP = "awakened-poe-trade.desktop"

def paths []: nothing -> record {
    {
        pob: (xdg data pobfrontend "Path of Building" Builds)
        pob_synced: ($nu.home-dir | path join sync games pob)
    }
}

export def link [cfg: record] {
    let p = paths
    # pobfrontend rewrites a build on save, so relinking under it would drop whatever it holds open
    let busy = process-running pobfrontend
    let relink = ($p.pob_synced | path exists) and not $busy and ($p.pob | path type) != symlink

    [
        (step relocate --done=(not $relink))
        (proton-decls)
        (awakened-decls)
    ]
}

export def system [cfg: record] {
    # straight to the binary, bypassing arch's wrapper: keeps its games gid and compiled-in /var/games/nethack
    file-link /usr/lib/nethack/nethack /usr/local/bin/nethack
}

export def relocate []: nothing -> nothing {
    let p = paths
    sync-link $p.pob $p.pob_synced games
}

# Not ~/.steam/root, a link steam.sh makes on first launch: a real dir there blocks it, so the tools go to the data dir.
def proton-decls []: nothing -> list {
    let compat = steam-root | path join compatibilitytools.d
    let ge = $"($PROTON_GE_VERSION)-x86_64"
    let ge_url = $"https://github.com/GloriousEggroll/proton-ge-custom/releases/download/($PROTON_GE_VERSION)/($ge).tar.gz"

    [
        (fetch-file $ge_url $PROTON_GE_SHA256 ($compat | path join $ge) --extract $ge)
        (fetch-file $OVERLAY_URL $OVERLAY_SHA256 ($compat | path join $OVERLAY_DIR) --extract $OVERLAY_DIR)
        # about 1.6 GB per old version, removed only once the pinned one is in place
        (step proton-prune $compat $ge --done=((proton-stale $compat $ge) | is-empty) --requires ($compat | path join $ge))
    ]
}

def proton-stale [compat: path, current: string]: nothing -> list<path> {
    glob ($compat | path join "GE-Proton*-x86_64") | where ($it | path basename) != $current
}

export def proton-prune [compat: path, current: string]: nothing -> nothing {
    for dir in (proton-stale $compat $current) { rm --recursive $dir }
}

# Points the PoE overlay at Steam's PoE log and Proton config once its own config exists.
def awakened-decls []: nothing -> list {
    # the package keeps the AppImage's Exec=AppRun, which is not on PATH: gtk-launch and the launcher refuse the entry
    let launcher = desktop-override $AWAKENED_DESKTOP { desktop-set {Exec: "awakened-poe-trade %U"} }
    let steam = steam-root | path join steamapps
    let config = xdg config awakened-poe-trade apt-data config.json

    if not ($config | path exists) { return [$launcher] }

    let edits = [
        [clientLog ($steam | path join common "Path of Exile" logs Client.txt)]
        [gameConfig ($steam | path join compatdata 238960 pfx drive_c users steamuser Documents "My Games" "Path of Exile" production_Config.ini)]
    ] | where { $in.1 | path exists } | each { json-set [$in.0] $in.1 }

    [$launcher (if ($edits | is-not-empty) { json-merge $config $edits })]
}
