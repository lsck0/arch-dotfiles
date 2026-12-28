#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [notify notify-failed root-run unit-active unit-exists cycle-next status-record status-print exclusive-run state-check]

const STATES = {permissive: Permissive, default: Default, restrictive: Restrictive}
# the unit whose run is the state; none is permissive
const UNITS = {restrictive: fw-lockdown.service, default: fw-inbound.service}
const RAISE_DEFAULT = "raise-default"
# one step down per press, so default is never reached through permissive
const CYCLE = [restrictive default permissive]

def index-of [state: string]: list<string> -> int {
    let states = $in
    let found = $states | enumerate | where item == $state
    assert (($found | length) == 1) $"index-of: ($state) is ($found | length) times in ($states | str join ', ')"
    $found.0.index
}

def current []: nothing -> string {
    assert ("permissive" not-in $UNITS) "current: permissive runs nothing, a unit of its own would never be looked at"
    assert ($UNITS | columns | all { $in in $STATES }) $"current: a unit for a state there is not: ($UNITS | columns | str join ', ')"
    assert ($UNITS.restrictive != $UNITS.default) $"current: ($UNITS.default) means two states"
    # a swap (Conflicts=) stops the old unit before the new one runs: a unit with a start job queued is already the state
    let starting = ^systemctl list-jobs --no-legend --plain | complete | get stdout | lines
        | parse --regex '^\s*\d+\s+(?<unit>\S+)\s+(?<type>\S+)' | where type in [start restart reload-or-start] | get unit
    if $UNITS.restrictive in $starting { "restrictive" } else if $UNITS.default in $starting { "default" } else if (
        unit-active $UNITS.restrictive
    ) { "restrictive" } else if (unit-active $UNITS.default) { "default" } else { "permissive" }
}

# one root call, one prompt at most; default from permissive only tightens: an unprompted verb (49-toggles.rules)
def "main _apply" [state: string]: nothing -> nothing {
    assert ($state in $STATES) $"firewall: ($state) is none of ($STATES | columns | str join ', ')"
    assert ($env.TOGGLE_LOCK_HELD? != null) "firewall: two applies at once could end between two states"
    assert (($CYCLE | sort) == ($STATES | columns | sort)) $"firewall: the cycle ($CYCLE | str join ', ') misses a state"
    assert ($RAISE_DEFAULT not-in $STATES) $"firewall: ($RAISE_DEFAULT) is a way to default, no state"
    assert (($CYCLE | index-of restrictive) < ($CYCLE | index-of permissive)) "firewall: lowering would toast as raising"
    let from = current
    let verb = if $state == default and $from == permissive { $RAISE_DEFAULT } else { $state }

    try { root-run firewall $verb } catch {|err|
        notify-failed Firewall $err.msg --to ($STATES | get $state) --now ($STATES | get (current))
        exit 1
    }

    let now = current
    if ($CYCLE | index-of $now) > ($CYCLE | index-of $from) {
        notify Firewall $"Lowered to ($STATES | get $now)" --critical
    } else {
        notify Firewall ($STATES | get $now)
    }
}

# portmaster and the nft table should agree; the text says so when they don't
def "main get" [--json] {
    let state = current
    let portmaster = unit-active portmaster.service

    let suffix = if $state != permissive and not $portmaster {
        " (Portmaster off)"
    } else if $state == permissive and $portmaster {
        " (Portmaster on)"
    } else {
        ""
    }

    let labels = $STATES | values
    assert (($labels | uniq | length) == ($labels | length)) $"get: two states read the same: ($labels | str join ', ')"
    assert ($labels | all { $in != "" }) "get: a state without a label"
    assert ($labels | all { "(" not-in $in }) $"get: a label reads as Portmaster's remark: ($labels | str join ', ')"
    assert (($STATES | columns | first) == permissive) "get: the bar shows the first state as off, that is no firewall"
    let text = $"($STATES | get $state)($suffix)"
    status-print (status-record Firewall $state --text $text --states ($STATES | columns) --available=(unit-exists $UNITS.restrictive)) $json
}

def "main toggle" [] {
    let from = current
    let to = $CYCLE | cycle-next $from
    assert ($to in $STATES) $"toggle: ($from) goes to ($to), no state"
    assert ($to != permissive or $from == default) $"toggle: one press drops ($from) to permissive"
    assert ($to != default or $from == restrictive) $"toggle: ($from) reaches default, the way down starts at restrictive"
    exclusive-run Firewall _apply $to
}

def "main set" [state: string] {
    state-check "firewall state" $state ($STATES | columns)
    assert ($state in $CYCLE) $"set: no press ever leaves ($state)"
    exclusive-run Firewall _apply $state
}

def "main permissive" [] {
    assert ("permissive" in $STATES) "main permissive: the state is gone, its verb is not"
    main set permissive
}

def "main default" [] {
    assert ("default" in $STATES) "main default: the state is gone, its verb is not"
    main set default
}

def "main restrictive" [] {
    assert ("restrictive" in $STATES) "main restrictive: the state is gone, its verb is not"
    main set restrictive
}

# Firewall: get [--json], set <state> or permissive|default|restrictive, toggle (one step down; bare call).
def main [] { main toggle }
