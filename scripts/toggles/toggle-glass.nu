#!/usr/bin/env -S nu --no-config-file
# Glass or solid for every translucent surface at once. The shell reads the state itself (Commons/Style.qml); each
# terminal includes an overlay after its generated style, carrying solid's opacity or power saver's lift on the glass;
# the browsers' chrome and discord take it from their theme verbs (palette.nu opacity-boost --toggled), rerun here.
use std/assert
use lib.nu [
    notify status-record status-print state-get state-set state-file cycle-next latest-run latest-superseded
    latest-want state-check toggle-log-err
]
use ../lib/state.nu [xdg file-trim process-running save-atomic]
use ../../configs/core/wallust/scripts/palette.nu [OPACITY_SAVER_LIFT]
use ../../configs/core/wallust/scripts/wallpaper.nu [wallpaper-get]

const MODES = {glass: Glass, solid: Solid}
const REPO = path self ../..
const INTERNAL = path self ../lib/internal.nu
# the modules whose theme verb writes the glass: firefox reads it at its next start, qutebrowser's page and discord live
const THEMED = [desktop/firefox desktop/qutebrowser socials/discord]
# the generated style each terminal's theme verb writes, its opacity key, the overlay its config includes after it
const TERMINALS = [
    {process: ghostty, style: [dotfiles ghostty-style.conf], key: "background-opacity", assign: " = ",
        overlay: ghostty-glass.conf, reload: [ghostty-reload]}
    {process: kitty, style: [kitty dotfiles-style.conf], key: background_opacity, assign: " ",
        overlay: kitty-glass.conf, reload: [pkill -USR1 -x kitty]}
]

def current []: nothing -> string {
    let stored = state-get glass
    assert ($stored == off or $stored in $MODES) $"current: the stored glass is ($stored), no press wrote that"
    if $stored == solid { "solid" } else { "glass" }
}

# The terminal's opacity over its generated one: opaque when solid, lifted in power saver, null when it stays (or no
# theme verb wrote one yet).
def overlay-opacity [terminal: record, mode: string]: nothing -> any {
    assert ($mode in $MODES) $"overlay-opacity: ($mode) is neither glass nor solid"
    assert ($OPACITY_SAVER_LIFT > 0) $"overlay-opacity: a lift of ($OPACITY_SAVER_LIFT) makes the glass thinner in power saver"
    assert ($terminal.assign =~ '^[ =]+$') $"overlay-opacity: ($terminal.key)($terminal.assign) reads as another key"
    if $mode == solid { return 1.0 }
    if (state-get powersaver --volatile) != on { return null }

    let line = file-trim (xdg config ...$terminal.style) | lines | where ($it | str starts-with $terminal.key) | get 0?
    let base = $line | default "" | parse --regex '(?<value>[0-9.]+)\s*$' | get value.0?
    if $base == null { return null }
    let opacity = [1.0 (($base | into float) + $OPACITY_SAVER_LIFT)] | math min | math round --precision 2
    assert ($opacity > 0) $"overlay-opacity: ($terminal.process) would be invisible at ($opacity)"
    $opacity
}

# Rewrites each terminal's overlay and reloads the running ones whose overlay changed.
def terminals-sync [mode: string]: nothing -> nothing {
    assert (($TERMINALS.overlay | uniq | length) == ($TERMINALS | length)) "terminals-sync: two terminals overwrite one overlay"
    assert (($TERMINALS.process | uniq | length) == ($TERMINALS | length)) "terminals-sync: a terminal twice reloads twice"
    assert ($TERMINALS.overlay | all { $in | str ends-with "-glass.conf" }) "terminals-sync: an overlay takes the name of another state"
    assert (($TERMINALS.key | uniq | length) == ($TERMINALS | length)) "terminals-sync: two terminals spell the opacity alike, one of them is wrong"
    assert ($TERMINALS.overlay | all { $in not-in ($TERMINALS.style | flatten) }) "terminals-sync: an overlay and the style it lifts look the same"
    assert ($TERMINALS.reload | all { $in | is-not-empty }) "terminals-sync: a terminal has no reload, its glass stays"
    assert ($TERMINALS.style | flatten | all { not ($in | str starts-with "/") }) "terminals-sync: a style outside the config dir"

    for terminal in $TERMINALS {
        let file = state-file $terminal.overlay
        let opacity = overlay-opacity $terminal $mode
        let text = if $opacity == null { "" } else { $"($terminal.key)($terminal.assign)($opacity)\n" }

        assert (($text | lines | length) <= 1) $"terminals-sync: ($terminal.overlay) holds one setting, not ($text)"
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
    assert ($INTERNAL | path exists) $"themed-sync: ($INTERNAL) moved, the theme verbs run through it"
    let modules = $THEMED | each {|module| $REPO | path join configs $module mod.nu }
    assert ($modules | all { path exists }) $"themed-sync: a module is gone: ($THEMED | str join ', ')"
    assert (($THEMED | uniq | length) == ($THEMED | length)) "themed-sync: a theme verb runs twice"
    let wallpaper = wallpaper-get
    if not ($wallpaper | path exists) { return }
    let run = ^nu --no-config-file $INTERNAL theme apply $wallpaper ...$THEMED | complete
    if $run.exit_code != 0 { toggle-log-err $"glass ($mode): the theme verbs failed: ($run.stderr | str trim)" }
}

def "main _apply" [mode: string]: nothing -> nothing {
    assert ($mode in $MODES) $"_apply: ($mode) is neither glass nor solid"
    if (latest-superseded) { return }
    state-set glass $mode
    assert ((current) == $mode) $"_apply: ($mode) was stored, (current) is read"
    terminals-sync $mode
    themed-sync $mode
    notify Glass ($MODES | get $mode)
}

def "main get" [--json] {
    let mode = current
    let labels = $MODES | values
    assert (($MODES | columns | first) == glass) "get: the bar shows the first mode as off, solid is the change"
    assert ($labels | all { $in != "" }) "get: a mode without a label"
    assert (($labels | uniq | length) == ($labels | length)) $"get: both modes read ($labels.0)"
    status-print (status-record Glass $mode --text ($MODES | get $mode) --states ($MODES | columns)) $json
}

def "main set" [mode: string] {
    state-check glass $mode ($MODES | columns)
    latest-run Glass $mode _apply $mode
}

def "main toggle" [] {
    assert (($MODES | columns | length) == 2) $"toggle: a second press no longer comes back: ($MODES | columns | str join ', ')"
    main set ($MODES | columns | cycle-next (latest-want | default (current)))
}

def "main glass" [] {
    assert ("glass" in $MODES) "main glass: the mode is gone, its verb is not"
    main set glass
}

def "main solid" [] {
    assert ("solid" in $MODES) "main solid: the mode is gone, its verb is not"
    main set solid
}

# toggle-powermode's saver flip: the terminals' overlays follow the saver without a toast
def "main sync" [] { terminals-sync (current) }

# Glass: get [--json], set <glass|solid> or glass|solid, toggle (bare call), sync (after a power saver flip).
def main [] { main toggle }
