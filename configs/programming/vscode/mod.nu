use std/assert
use module.nu *
use ../../core/wallust/scripts/font.nu [PX_PER_PT font-load]
use ../../core/wallust/scripts/palette.nu [SHADE_CHROME hex-to-rgb rgb-to-hex shade]

export const meta = {packages: {pacman: [vscodium-bin]}}

# codium and code read different config and extension roots, so the settings follow the binary that is present
const EDITIONS = [[bin config extensions]; [codium VSCodium ".vscode-oss"] [code Code ".vscode"]]

# Merged, not rendered: VSCodium rewrites settings.json from its settings UI and keeps its own keys there.
def settings [user_dir: path]: nothing -> record {
    let p = palette-load

    let theme = if $p == null { {} } else {
        assert ($p.light in ["0" "1"]) $"vscode: light is ($p.light), every other value reads as dark"
        assert ($p.fg != $p.bg_conditioned) $"vscode: text and background are both ($p.fg)"
        let chrome = $p.bg_conditioned | hex-to-rgb | shade $SHADE_CHROME | rgb-to-hex --prefix "#"

        {
            # the base theme carries every token not overridden here, so its luminance must match
            "workbench.colorTheme": (if $p.light == "1" { "Default Light Modern" } else { "Default Dark Modern" })
            "workbench.colorCustomizations": {
                "editor.background": $p.bg_conditioned
                "editor.foreground": $p.fg
                "sideBar.background": $chrome
                "activityBar.background": $chrome
                "statusBar.background": $chrome
                "titleBar.activeBackground": $chrome
                "tab.activeBackground": $p.bg_conditioned
                "tab.inactiveBackground": $chrome
                "focusBorder": $p.c4
                "terminal.background": $p.bg_conditioned
                "terminal.foreground": $p.fg
            }
        }
    }

    let font = font-load

    # the font roles are points, vscodium's sizes css pixels
    let typeface = {
        "editor.fontFamily": $"'($font.mono)', 'monospace'"
        "editor.fontSize": ($font.size * $PX_PER_PT | math round)
        "workbench.experimental.fontFamily": $"'($font.family)', sans-serif"
        "workbench.experimental.fontSize": ($font.ui_size * $PX_PER_PT | math round)
    }

    assert ($typeface."editor.fontSize" > 0) $"vscode: an editor font of ($typeface."editor.fontSize") px"
    assert ($typeface."workbench.experimental.fontSize" > 0) $"vscode: an interface font of ($typeface."workbench.experimental.fontSize") px"

    let base = open config/settings.json
    assert ($typeface | merge $theme | columns | all { $in not-in $base }) "vscode: settings.json sets a key the font or the palette replaces"
    assert equal $base."telemetry.telemetryLevel" off "vscode: its telemetry is on"

    json-merge ($user_dir | path join settings.json) ($base | merge $typeface | merge $theme)
}

def edition []: nothing -> any {
    assert equal ($EDITIONS.bin | uniq) $EDITIONS.bin "vscode: two editions share a command"
    assert equal ($EDITIONS.config | uniq) $EDITIONS.config "vscode: two editions share a config dir"
    $EDITIONS | where {|e| command-exists $e.bin } | get --optional 0
}

export def link [cfg: record] {
    let edition = edition
    if $edition == null { return [] }
    let user_dir = xdg config $edition.config User
    let installed = glob ($nu.home-dir | path join $edition.extensions extensions "vscodevim.vim-*") | is-not-empty

    [
        (files-into $user_dir config/keybindings.json)
        (settings $user_dir)
        # the cli's node warns DEP0169 (url.parse) on every download, noise in the apply's output
        (exec vim-mode [env NODE_OPTIONS=--no-deprecation $edition.bin --install-extension vscodevim.vim]
            --done=$installed --undo [$edition.bin --uninstall-extension vscodevim.vim] --network)
    ]
}

export def theme [cfg: record, wallpaper: string] {
    let edition = edition
    if $edition == null { return [] }
    settings (xdg config $edition.config User)
}
