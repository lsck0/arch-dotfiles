use module.nu *
use ../spotify/mod.nu [spicetify-palette]
use ../apps/mod.nu [ELECTRON_SECRET_STORE]
use ../../core/wallust/scripts/palette.nu [RADIUS_PX]
use ../../core/wallust/scripts/font.nu [font-load]
use scripts/fluxer-voice.nu [DEVTOOLS_PORT]
use ../../base/nftables/mod.nu [DEVTOOLS_DIR devtools-guard devtools-port-args]

const DEVTOOLS_NAME = "fluxer"

# the guard file appearing (the system layer, after this) re-plans the devtools port
export const meta = {
    doc: "Fluxer chat client, recolored live from the wal palette"
    deps: [core/wallust]
    packages: {pacman: [fluxer-bin websocat]}
    inputs: [$"($DEVTOOLS_DIR)/($DEVTOOLS_NAME).nft"]
}

# a stable path in Fluxer's own config dir for the one link in README.md; Fluxer watches a linked file
const THEME = "wal.theme.css"

export def link [cfg: record] {
    # without the port fluxer-voice waits
    let args = [...$ELECTRON_SECRET_STORE ...(devtools-port-args $DEVTOOLS_NAME $DEVTOOLS_PORT)]
    [
        (desktop-exec app.fluxer.FluxerDesktop.desktop /usr/bin/fluxer --args $args)
        (link-commands scripts/fluxer-voice.nu)
        (unit-file services/fluxer-voice.service)
        (dropin app-app.fluxer.FluxerDesktop-.scope services/fluxer-scope.conf)
    ]
}

# CDP on DEVTOOLS_PORT has no auth: fw-devtools (base/nftables) keeps every uid but the desktop owners' off it
export def system [cfg: record] {
    devtools-guard $DEVTOOLS_NAME $DEVTOOLS_PORT
}

export def theme [cfg: record, wallpaper: string] {
    let c = spicetify-palette
    if $c == null { return [] }
    let font = font-load
    file-render config/wal.theme.css (xdg config fluxer $THEME) {
        bg: $c.main, fg: $c.text, subtext: $c.subtext, accent: $c.button, elevated: $c.main-elevated
        highlight: $c.highlight, danger: $c.notification-error, radius: $RADIUS_PX, font: $font.family, scale: $font.scale
    } --generated
}
