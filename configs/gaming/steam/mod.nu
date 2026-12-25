use module.nu *
use std/assert
use ../../core/wallust/scripts/font.nu [font-load]
use scripts/steam-launch-options.nu [LAUNCH_OPTIONS_DEFAULT launch-options-fingerprint steam-open steam-root wanted-file]
use scripts/steam-bootstrap.nu [bootstrap-pending]

# lib32-vulkan-radeon: vulkan for steam's and proton's 32-bit games on amd
export const meta = {
    deps: [gaming/gamemode gaming/mangohud]
    packages: {pacman: [millennium steam], native: [lib32-vulkan-radeon]}
}

export const options = {
    launch_options: {
        type: string
        default: $LAUNCH_OPTIONS_DEFAULT
        doc: "Launch options filled into every installed game whose own are empty or ours; empty for none, %command% is the game"
        label: "Game launch options"
        scope: user
    }
    millennium: {
        type: bool
        default: true
        doc: "The Millennium client mod with the themed cyberpunk skin; off unlinks it for this login, the package stays"
        label: "Millennium skin"
        scope: user
    }
}

# Pending while steam is open, so the key is recorded only once a fill got through.
export def launch-options []: nothing -> nothing {
    assert ("scripts/steam-launch-options.nu" | path exists) $"launch-options: ran outside the module, in ($env.PWD)"
    if (steam-open) {
        print "steam is open, it overwrites localconfig.vdf on exit"
        exit $EXIT_PENDING
    }
    ^nu --no-config-file scripts/steam-launch-options.nu
}

def theme-dir []: nothing -> path {
    let dir = steam-root | path join millennium themes cyberpunk
    # link's activeTheme names it
    assert equal ($dir | path basename) cyberpunk $"theme-dir: ($dir) is not the active theme"
    $dir
}

export def link [cfg: record] {
    assert ($LAUNCH_OPTIONS_DEFAULT | str contains "%command%") $"link: ($LAUNCH_OPTIONS_DEFAULT) never starts the game"
    let theme = theme-dir
    # off: the links into millennium go, so this login's steam starts the stock client
    let bootstrap = [nu --no-config-file scripts/steam-bootstrap.nu] ++ (if $cfg.millennium { [] } else { [--no-millennium] })

    let decls = [
        (desktop-exec steam.desktop /usr/bin/steam --command ($env.PWD | path join scripts steam-launch.nu))
        (if $cfg.millennium {
            [
                (files-into $theme ...(glob config/themes/cyberpunk/*))
                (json-merge (xdg config millennium config.json) [(json-set [themes activeTheme] cyberpunk)])
            ]
        })
        (if $cfg.launch_options != $LAUNCH_OPTIONS_DEFAULT { file-text (wanted-file) $cfg.launch_options })
        (link-commands scripts/steam-launch-options.nu)
        (step launch-options --key (launch-options-fingerprint $cfg.launch_options))
        # a client update can reset the links at any time, so the hook stays while millennium is on
        (if $cfg.millennium {
            let installed = "%h/.local/share/Steam/package/steam_client_ubuntu12.installed"
            user-hook steam-bootstrap scripts/steam-bootstrap.nu --no-brake --watch [$installed]
        })
        (exec steam-bootstrap $bootstrap --done=(not (bootstrap-pending --no-millennium=(not $cfg.millennium))))
    ]

    let all = $decls | decls-flatten
    let inside = $all | where { $in.target | str starts-with $"($theme)/" }
    assert ($cfg.millennium or ($inside | is-empty)) $"link: millennium is off and ($inside | length) theme files stay"
    assert ($all | where kind == exec and target == steam-bootstrap | is-not-empty) "link: nothing would take the millennium links back"
    assert (($theme | path join colors.css) not-in $all.target) "link: theme's palette would be written over"
    $decls
}

# wallust renders the palette only into its cache and millennium ignores links out of the theme dir, so it is copied
export def theme [cfg: record, wallpaper: string] {
    if not $cfg.millennium { return [] }
    let family = font-load | get family
    let css = $":root {\n    --cp-font: \"($family)\", \"JetBrainsMono Nerd Font\", sans-serif;\n}\n"
    let palette = xdg cache wal colors-steam.css

    assert ('"' not-in $family) $"theme: ($family) would end the css string"
    let decls = [
        (file-text (theme-dir | path join font.css) $css --generated)
        (exec steam-palette [cp $palette (theme-dir | path join colors.css)] --requires $palette)
    ]

    assert equal $decls.1.requires $palette "theme: the copy would run before wallust rendered it"
    $decls
}
