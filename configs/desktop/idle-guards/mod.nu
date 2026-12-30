use module.nu *
use std/assert

export const meta = {packages: {pacman: [libpulse playerctl]}}

export const options = {
    guards: {
        type: list<string>
        default: [media mic ssh]
        choices: [media mic ssh]
        doc: "What holds off sleep: media (a player plays), mic (a microphone records), ssh (an ssh session is open)"
        label: "Sleep guards"
        scope: user
    }
}

const SCRIPTS = [agent-guard.nu sleep-guard.nu inhibitor.nu]
# unit names stay literal for the ledger; the agent guard runs from the agents' hooks, not a unit
const UNITS = [
    [guard unit while];
    [media idle-guard-media.service "media plays"]
    [mic idle-guard-mic.service "a microphone records"]
    [ssh idle-guard-ssh.service "an ssh session is open"]
]
export const AGENT_GUARD = ".config/idle-guards/agent-guard.nu"
# an agent module's meta input: the guard appearing re-plans its hooks
export const AGENT_GUARD_INPUT = $"~/($AGENT_GUARD)"

# A hook entry, or one hook, that runs the guard: an entry nests its hooks, a hook carries the command itself.
export def guard-hook []: record -> bool {
    [$in] ++ ($in.hooks? | default []) | any { $in.command? | default "" | str contains agent-guard }
}

# Every event's entries other tools put there, then wanted's (the guard's, {} while it is missing); an event left empty
# is dropped.
export def guard-hooks-merge [current: record, wanted: record]: nothing -> record {
    # an entry it could not find again would be added once more by every apply
    let unknown = $wanted | values | flatten | where { not ($in | guard-hook) }
    assert equal $unknown [] "guard-hooks-merge: a wanted entry does not run the guard"

    let merged = $current | columns | append ($wanted | columns) | uniq | each {|event|
        let entries = $current | get --optional $event | default []
            | where { not ($in | guard-hook) }
            | append ($wanted | get --optional $event | default [])
        if ($entries | is-empty) { null } else { {$event: $entries} }
    } | into record

    let foreign = {|hooks| $hooks | values | flatten | where { not ($in | guard-hook) } }
    assert equal (do $foreign $merged) (do $foreign $current) "guard-hooks-merge: another tool's hook changed"
    assert ($merged | values | all { is-not-empty }) $"guard-hooks-merge: an event without entries: ($merged | to nuon)"
    $merged
}

export def link [cfg: record] {
    let dir = xdg config idle-guards
    let guard_script = open --raw scripts/sleep-guard.nu
    assert equal $UNITS.guard $options.guards.choices "idle-guards: a guard to choose without a unit"
    assert ($UNITS | all {|u| $u.unit == $"idle-guard-($u.guard).service" }) $"idle-guards: units and guards mixed up: ($UNITS | to nuon)"
    assert ($UNITS.guard | all {|guard| $guard_script | str contains $'def "main ($guard)"' }) "idle-guards: a unit for a guard sleep-guard.nu lacks"
    let unit = open --raw services/idle-guard.service
    assert ($unit | str contains "/.config/idle-guards/sleep-guard.nu @GUARD@") "idle-guards: the units run no sleep-guard.nu"
    assert (($AGENT_GUARD | path basename) in $SCRIPTS) $"idle-guards: the agents' hooks run ($AGENT_GUARD), which is not installed"

    [
        ($SCRIPTS | each {|script| file-copy $"scripts/($script)" ($dir | path join $script) --mode 755 })
        ($UNITS | where guard in $cfg.guards | each {|u|
            unit-file services/idle-guard.service --name $u.unit --values {GUARD: $u.guard, WHILE: $u.while} --enable
        })
    ]
}

export def system [cfg: record] {
    polkit-rules config/49-idle-guards.rules
}
