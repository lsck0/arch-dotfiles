use module.nu *

# XIVLauncher with its game config and the Dalamud plugins of the owner's collection
export const meta = {packages: {pacman: [rsync xivlauncher-bin]}, backup: {secrets: true}}

# the manifest keys chosen here rather than published with a version
const MANIFEST_CHOICES = [Disabled Testing InstalledFromUrl]

const XLCORE = ".xlcore"
const DALAMUD_BACKUP_EXCLUDES = [vnavmesh/meshcache/ BossMod/replays/ Questionable/PathData/ '*.bak']

export const options = {
    mangohud: {
        type: bool
        default: true
        doc: "Start XIVLauncher with MANGOHUD=1, the overlay over the game"
        label: "MangoHud"
        scope: user
    }
}

def paths []: nothing -> record {
    let xl = $nu.home-dir | path join $XLCORE
    let saved = secret-path state ffxiv
    let dalamud = secret-path state dalamud

    {
        xl: $xl, config: ($xl | path join ffxivConfig), launcher: ($xl | path join launcher.ini)
        seed: {config: (host-seed $saved ffxivConfig), launcher: (host-seed $saved launcher.ini)}
        saved: (host-file $saved)
        dalamud: {
            config: ($xl | path join dalamudConfig.json), plugins: ($xl | path join installedPlugins)
            manifests: ($dalamud | path join manifests), saved: (host-file $dalamud)
            seed: {
                config: (host-seed $dalamud dalamudConfig.json), ui: (host-seed $dalamud dalamudUI.ini)
                plugin_configs: (host-seed $dalamud pluginConfigs)
            }
        }
    }
}

# Seeded once: the game and dalamud rewrite these files in place.
export def link [cfg: record] {
    let p = paths
    let launcher = if $cfg.mangohud { desktop-exec XIVLauncher.desktop xivlauncher-core --env-vars {MANGOHUD: "1"} }
    if not (command-exists xivlauncher-core) { return $launcher }
    [$launcher (game-decls $p) (dalamud-decls $p)]
}

def game-decls [p: record]: nothing -> list {
    if not (secret-is-plaintext $p.seed.launcher) { return [] }
    # read from the seed until the first apply copies it, so GamePath exists before the launcher's first start
    let ini = if ($p.launcher | path exists) { $p.launcher } else { $p.seed.launcher }
    let game = open --raw $ini | lines | parse "GamePath={path}" | get --optional 0.path

    [
        (step seed --creates ($p.config | path join FFXIV.cfg))
        (exec ffxiv-launcher [cp -n $p.seed.launcher $p.launcher] --creates $p.launcher)
        # the launcher's free-space check throws DriveNotFoundException while GamePath is missing (before an install)
        (if ($game | is-not-empty) { exec ffxiv-game-path [mkdir -p $game] --creates $game })
    ]
}

def dalamud-decls [p: record]: nothing -> list {
    if not (secret-is-plaintext $p.dalamud.seed.config) { return [] }
    let delisted = xdg cache dalamud-restore
    let manifests = glob ($p.dalamud.manifests | path join *.json)
        | where {|m| not ($delisted | path join $"($m | path parse | get stem).delisted" | path exists) }

    [
        (step dalamud-seed --creates $p.dalamud.config)
        ($manifests | each {|m|
            let name = $m | path parse | get stem
            let plugin = $p.dalamud.plugins | path join $name
            exec $"dalamud-plugin-($name)" [./scripts/plugin-restore.nu $m $p.dalamud.plugins] --creates $plugin --network
        })
    ]
}

export def seed []: nothing -> nothing {
    let p = paths
    mkdir $p.config
    ^cp -rnT $p.seed.config $p.config
    secret-seed-mark $p.config
}

export def dalamud-seed []: nothing -> nothing {
    let p = paths
    mkdir ($p.xl | path join pluginConfigs)
    ^cp -n $p.dalamud.seed.config $p.dalamud.config
    ^cp -n $p.dalamud.seed.ui ($p.xl | path join dalamudUI.ini)
    ^cp -rnT $p.dalamud.seed.plugin_configs ($p.xl | path join pluginConfigs)
    secret-seed-mark $p.xl
}

# Each half backs up on its own; a missing one fails the verb after the other is saved.
export def backup [cfg: record]: nothing -> nothing {
    let p = paths
    let missing = [($p.config | path join FFXIV.cfg) $p.dalamud.config] | where not ($it | path exists)

    if ($p.config | path join FFXIV.cfg | path exists) { game-backup $p }
    if ($p.dalamud.config | path exists) { dalamud-backup $p }
    if ($missing | is-not-empty) { error make {msg: $"no ($missing | str join ', ')"} }
}

def game-backup [p: record]: nothing -> nothing {
    secret-seed-guard $p.config $p.seed.config
    mkdir $p.saved
    (^rsync -a --delete --prune-empty-dirs --include 'FFXIV*.cfg' --include 'FFXIV_CHR*/' --include 'FFXIV_CHR*/*.DAT'
        --exclude '*' $"($p.config)/" ($p.saved | path join ffxivConfig))
    open --raw $p.launcher | lines | where not ($it | str starts-with "CurrentAccountId=") | to text
    | save --force ($p.saved | path join launcher.ini)
}

# Whether a plugin's choices differ from the saved ones. plugin-restore.nu installs the current version whatever the
# manifest says, and saving each machine's own version would have two machines overwrite each other at every sync.
def manifest-changed [manifest: path, saved: path]: nothing -> bool {
    if not ($saved | path exists) { return true }
    (open $manifest | select --optional ...$MANIFEST_CHOICES) != (open $saved | select --optional ...$MANIFEST_CHOICES)
}

def dalamud-backup [p: record]: nothing -> nothing {
    let dalamud = $p.dalamud
    secret-seed-guard $p.xl $dalamud.seed.config
    mkdir $dalamud.manifests $dalamud.saved
    cp --force $dalamud.config ($p.xl | path join dalamudUI.ini) $dalamud.saved
    let excludes = $DALAMUD_BACKUP_EXCLUDES | each {|e| [--exclude $e] } | flatten
    ^rsync -a --delete ...$excludes $"($p.xl | path join pluginConfigs)/" ($dalamud.saved | path join pluginConfigs)

    for dir in (glob ($dalamud.plugins | path join *) --no-file) {
        let name = $dir | path basename
        let newest = glob ($dir | path join *) --no-file | sort --natural | last

        if $newest == null { continue }
        let manifest = $newest | path join $"($name).json"
        let saved = $dalamud.manifests | path join $"($name).json"
        if ($manifest | path exists) and (manifest-changed $manifest $saved) { cp --force $manifest $dalamud.manifests }
    }
}
