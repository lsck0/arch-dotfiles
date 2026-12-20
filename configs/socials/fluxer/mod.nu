use module.nu *
use ../spotify/mod.nu [spicetify-palette]
use ../apps/mod.nu [ELECTRON_SECRET_STORE]
use ../../core/wallust/scripts/palette.nu [RADIUS_PX]
use ../../core/wallust/scripts/font.nu [font-load]
use scripts/fluxer-voice.nu [DEVTOOLS_PORT]
use ../../base/nftables/mod.nu [DEVTOOLS_DIR devtools-guard devtools-guard-file]

# its theme reads spotify's spicetify colours, as discord's does, so it runs after spotify's
# the guard file appearing (the system layer, after this) re-plans the devtools port
export const meta = {deps: [socials/spotify], packages: {pacman: [fluxer-bin websocat]}, inputs: [$"($DEVTOOLS_DIR)/fluxer.nft"]}

# a stable path in Fluxer's own config dir for the one link in README.md; Fluxer watches a linked file
const THEME = "wal.theme.css"

export def link [cfg: record] {
    # the port only behind its guard: unguarded, every local uid could drive the client (fluxer-voice then waits)
    let port = if (devtools-guard-file fluxer | path exists) { [$"--remote-debugging-port=($DEVTOOLS_PORT)"] } else { [] }
    let args = [...$ELECTRON_SECRET_STORE ...$port]
    [
        (desktop-exec app.fluxer.FluxerDesktop.desktop /usr/bin/fluxer --args $args)
        (link-commands scripts/fluxer-voice.nu)
        (unit-file services/fluxer-voice.service)
        (dropin app-app.fluxer.FluxerDesktop-.scope services/fluxer-scope.conf)
    ]
}

# CDP on DEVTOOLS_PORT has no auth: fw-devtools (base/nftables) keeps every uid but the desktop owners' off it
export def system [cfg: record] {
    devtools-guard fluxer $DEVTOOLS_PORT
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
