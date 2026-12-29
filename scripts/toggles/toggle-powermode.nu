#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [
    status-record status-print notify notify-failed root-run state-get state-set state-clear state-file shell-call
    cycle-next exclusive-run state-check hyprland-instance failure-raise toggle-log-err
]
use ../lib/platform.nu [platform-load]
use ../../configs/desktop/hyprland/scripts/reload.nu [hyprland-reload]

# auto is no forced mode: tlp picks by the power source
const MODES = {auto: Auto, balanced: Balanced, performance: Performance, power-saver: "Power saver"}
const REPO = path self ../..
const GLASS = path self toggle-glass.nu
# "<profile> <power source>"; tlp 1.11 no longer records a forced mode
const TLP_PROFILE = "/run/tlp/last_pwr"
const TLP_PROFILES = {"0": performance, "1": balanced, "2": power-saver}
# the root helper's word for auto: tlp start drops the forced profile
const TLP_AUTO = "start"
const UNSET = "off"
const SAVER_VALUES = [on off]

# The mode forced here while tlp still runs its profile, or its record is unreadable; else auto.
def current []: nothing -> string {
    let forced = $MODES | columns | where $it != auto | sort
    assert (($TLP_PROFILES | values | sort) == $forced) $"current: tlp's profiles are not the forced modes: ($forced | str join ', ')"
    assert ($TLP_PROFILES | columns | all { $in =~ '^\d$' }) "current: tlp records a digit"
    assert ($TLP_PROFILE | str starts-with "/run/") $"current: ($TLP_PROFILE) would outlive the boot it describes"
    assert ($UNSET not-in $MODES) $"current: a mode never forced reads as ($UNSET), which is one"

    let stored = state-get powermode --volatile
    assert ($stored != auto) "current: auto is stored by clearing the mode"
    if $stored not-in $MODES { return "auto" }
    let code = try { open --raw $TLP_PROFILE | split row " " | first | str trim } catch { return $stored }
    if ($TLP_PROFILES | get --optional $code) == $stored { $stored } else { "auto" }
}

def on-battery []: nothing -> bool {
    assert ($REPO | path join platforms | path exists) $"on-battery: no platform file under ($REPO)"
    let form_factor = (platform-load $REPO).form_factor
    assert ($form_factor != "") "on-battery: a machine without a form factor never reads as a laptop"
    $form_factor == laptop and (
        ^busctl get-property org.freedesktop.UPower /org/freedesktop/UPower org.freedesktop.UPower OnBattery | complete
    ).stdout == "b true\n"
}

# The one saver rule: forced power-saver, or auto on a laptop's battery; a forced balanced or performance wins.
def saver []: nothing -> bool {
    assert ("power-saver" in $MODES) "saver: the forced saver has another name now"
    assert ("auto" in $MODES) "saver: the battery rule hangs on auto"
    match (current) { power-saver => true, auto => (on-battery), _ => false }
}

# Reloads ghostty, hyprland (with the monitor layout and the shader) and the bar, only when the saver state flips.
def saver-sync []: nothing -> nothing {
    assert ($GLASS | path exists) $"saver-sync: ($GLASS) moved, the terminals would keep their glass"
    if (current) == auto { state-clear powermode --volatile }
    let saver = if (saver) { "on" } else { "off" }

    let stored = state-get powersaver --volatile
    assert ($stored in $SAVER_VALUES) $"saver-sync: the saver is stored as ($stored)"
    let flipped = $stored != $saver
    if $flipped { state-set powersaver $saver --volatile }

    # one blur pass in power saver: the terminals' glass lifts with it (the shell's follows Power.saver). Run on every
    # sync, flip or not: the lifted overlay persists, the saver flag does not, so the shell's start after a reboot
    # drops a lift the last session left; it rewrites and reloads only on a change
    let glass = ^$GLASS sync | complete
    if $glass.exit_code != 0 { toggle-log-err $"power saver ($saver): glass sync failed: ($glass.stderr | str trim)" }
    if not $flipped { return }

    let ghostty_conf = state-file ghostty-powersave.conf --volatile
    if $saver == on { "cursor-style-blink = false\n" | save --force $ghostty_conf } else { rm --force $ghostty_conf }

    # desktop/ghostty links it, and complete does not catch a command that is not there
    if (which ghostty-reload | is-not-empty) {
        try { ^ghostty-reload | complete | failure-raise ghostty-reload } catch {|err|
            toggle-log-err $"power saver ($saver): ghostty-reload failed: ($err.msg)"
        }
    }

    # outside a Hyprland session (a tty, a unit) there is nothing to reload
    if (hyprland-instance) != "" { try { hyprland-reload } catch {|err| toggle-log-err $"power saver ($saver): ($err.msg)" } }

    shell-call shell reloadPowerMode | complete | ignore
}

def "main _apply" [mode: string]: nothing -> nothing {
    assert ($mode in $MODES) $"power mode: ($mode) is none of ($MODES | columns | str join ', ')"
    assert ($env.TOGGLE_LOCK_HELD? != null) "power mode: two applies at once would leave tlp and the saver apart"
    assert ($TLP_AUTO not-in $MODES) $"power mode: ($TLP_AUTO) is tlp's own word, not a mode"
    assert ($GLASS | str ends-with "/toggle-glass.nu") $"power mode: ($GLASS) knows no sync"
    try { root-run tlp (if $mode == auto { $TLP_AUTO } else { $mode }) } catch {|err|
        notify-failed "Power mode" $err.msg --to ($MODES | get $mode) --now ($MODES | get (current))
        exit 1
    }

    if $mode == auto { state-clear powermode --volatile } else { state-set powermode $mode --volatile }
    assert ((state-get powermode --volatile) == (if $mode == auto { $UNSET } else { $mode })) $"power mode: ($mode) was not stored"
    saver-sync

    notify "Power mode" ($MODES | get $mode)
}

def "main get" [--json] {
    let mode = current
    assert ($mode in $MODES) $"get: ($mode) is none of ($MODES | columns | str join ', ')"
    let available = which tlp | is-not-empty
    let labels = $MODES | values
    assert (($MODES | columns | first) == auto) "get: the bar shows the first mode as off, that is tlp's own choice"
    assert ($labels | all { $in != "" }) "get: a mode without a label"
    assert (($labels | uniq | length) == ($labels | length)) $"get: two modes read the same: ($labels | str join ', ')"

    status-print (status-record "Power mode" $mode --text ($MODES | get $mode) --states ($MODES | columns) --available=$available) $json
}

# auto is a stop of its own: else the first press leaves it for good
def "main toggle" [] {
    let next = $MODES | columns | cycle-next (current)
    assert (($MODES | columns | length) == ($TLP_PROFILES | columns | length) + 1) "toggle: a press reaches a mode tlp has no profile for"
    assert ($next in $MODES) $"toggle: ($next) is no mode"
    main set $next
}

def "main set" [mode: string] {
    state-check "power mode" $mode ($MODES | columns)
    assert ($mode == auto or $mode in ($TLP_PROFILES | values)) $"set: tlp would never report ($mode) back"
    exclusive-run "Power mode" _apply $mode
}

def "main auto" [] {
    assert ("auto" in $MODES) "main auto: the mode is gone, its verb is not"
    main set auto
}

def "main balanced" [] {
    assert ("balanced" in $MODES) "main balanced: the mode is gone, its verb is not"
    main set balanced
}

def "main performance" [] {
    assert ("performance" in $MODES) "main performance: the mode is gone, its verb is not"
    main set performance
}

def "main power-saver" [] {
    assert ("power-saver" in $MODES) "main power-saver: the mode is gone, its verb is not"
    main set power-saver
}

def "main sync" [] {
    saver-sync
    assert ((state-get powersaver --volatile) in $SAVER_VALUES) "main sync: the saver was not stored, the shell reads it"
}

# Power mode: get [--json], set <mode> or auto|balanced|performance|power-saver, toggle (next; bare call).
def main [] { main toggle }
