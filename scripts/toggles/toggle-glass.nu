#!/usr/bin/env -S nu --no-config-file
# Glass or solid for every translucent surface at once. The shell reads the state itself (Commons/Style.qml); each
# terminal includes an overlay after its generated style, carrying solid's opacity or power saver's lift on the glass;
# the browsers' chrome takes it from their theme verbs (palette.nu opacity-boost --toggled), rerun here.
use lib.nu [
    notify status-record status-print state-get state-set state-file cycle-next latest-run latest-superseded
    latest-want state-check toggle-log-err
]
use ../lib/state.nu [xdg file-trim process-running save-atomic]
use ../../configs/core/wallust/scripts/palette.nu [OPACITY_SAVER_LIFT]
use ../../configs/core/wallust/scripts/wallpaper.nu [wallpaper-get]

const MODES = {glass: Glass, solid: Solid}
const INTERNAL = path self ../lib/internal.nu
# the modules whose theme verb writes a glass the app cannot reread live: firefox at its next start, qutebrowser's page
const THEMED = [desktop/firefox desktop/qutebrowser]
# the generated style each terminal's theme verb writes, its opacity key, the overlay its config includes after it
const TERMINALS = [
    {process: ghostty, style: [dotfiles ghostty-style.conf], key: "background-opacity", assign: " = ",
        overlay: ghostty-glass.conf, reload: [ghostty-reload]}
    {process: kitty, style: [kitty dotfiles-style.conf], key: background_opacity, assign: " ",
        overlay: kitty-glass.conf, reload: [pkill -USR1 -x kitty]}
]

def current []: nothing -> string { if (state-get glass) == solid { "solid" } else { "glass" } }

# The terminal's opacity over its generated one: opaque when solid, lifted in power saver, null when it stays (or no
# theme verb wrote one yet).
def overlay-opacity [terminal: record, mode: string]: nothing -> any {
    if $mode == solid { return 1.0 }
    if (state-get powersaver --volatile) != on { return null }

    let line = file-trim (xdg config ...$terminal.style) | lines | where ($it | str starts-with $terminal.key) | get 0?
    let base = $line | default "" | parse --regex '(?<value>[0-9.]+)\s*$' | get value.0?
    if $base == null { return null }
    [1.0 (($base | into float) + $OPACITY_SAVER_LIFT)] | math min | math round --precision 2
}

# Rewrites each terminal's overlay and reloads the running ones whose overlay changed.
def terminals-sync [mode: string]: nothing -> nothing {
    for terminal in $TERMINALS {
        let file = state-file $terminal.overlay
        let opacity = overlay-opacity $terminal $mode
        let text = if $opacity == null { "" } else { $"($terminal.key)($terminal.assign)($opacity)\n" }

        if (file-trim $file) == ($text | str trim) { continue }
        if $text == "" { rm --force $file } else { $text | save-atomic $file }

        if (process-running $terminal.process) and (which $terminal.reload.0 | is-not-empty) {
            let run = ^$terminal.reload.0 ...($terminal.reload | skip 1) | complete
            if $run.exit_code != 0 { toggle-log-err $"glass ($mode): ($terminal.process) reload failed: ($run.stderr | str trim)" }
        }
    }
}

# A failure is logged: a theme switch running at the time reruns these verbs itself, under the new state.
def themed-sync [mode: string]: nothing -> nothing {
    let wallpaper = wallpaper-get
    if not ($wallpaper | path exists) { return }
    let run = ^nu --no-config-file $INTERNAL theme apply $wallpaper ...$THEMED | complete
    if $run.exit_code != 0 { toggle-log-err $"glass ($mode): the browsers' theme verbs failed: ($run.stderr | str trim)" }
}

def "main _apply" [mode: string]: nothing -> nothing {
    if (latest-superseded) { return }
    state-set glass $mode
    terminals-sync $mode
    themed-sync $mode
    notify Glass ($MODES | get $mode)
}

def "main get" [--json] {
    let mode = current
    status-print (status-record Glass $mode --text ($MODES | get $mode) --states ($MODES | columns)) $json
}

def "main set" [mode: string] {
    state-check glass $mode ($MODES | columns)
    latest-run Glass $mode _apply $mode
}

def "main toggle" [] { main set ($MODES | columns | cycle-next (latest-want | default (current))) }
def "main glass" [] { main set glass }
def "main solid" [] { main set solid }

# toggle-powermode's saver flip: the terminals' overlays follow the saver without a toast
def "main sync" [] { terminals-sync (current) }

# Glass: get [--json], set <glass|solid> or glass|solid, toggle (bare call), sync (after a power saver flip).
def main [] { main toggle }
