use module.nu *
use ../../desktop/idle-guards/mod.nu [AGENT_GUARD AGENT_GUARD_INPUT guard-hook]

# after idle-guards: hooks go in once its agent-guard exists; as an input, the guard appearing re-plans them
export const meta = {
    deps: [desktop/idle-guards]
    packages: {pacman: [gemini-cli]}
    inputs: [$AGENT_GUARD_INPUT]
}

# a tool approved at a prompt resumes the turn without BeforeAgent, so AfterTool re-arms (BeforeTool is rtk's)
const GUARD_EVENTS = {BeforeAgent: turn-start, AfterTool: turn-start, AfterAgent: turn-end, Notification: turn-end, SessionEnd: turn-end}

# Each guard event's hook groups: the ones others put there, then the guard's while it exists.
def guard-hooks [settings: path]: nothing -> list<record> {
    let guard = $nu.home-dir | path join $AGENT_GUARD
    let current = try { open $settings | get --optional hooks | default {} } catch { {} }

    $GUARD_EVENTS | items {|event, action|
        let kept = $current | get --optional $event | default []
            | where { not ($in | guard-hook) }

        let own = if ($guard | path exists) { [{hooks: [{type: command, name: agent-guard, command: $"($guard) ($action)"}]}] } else { [] }
        let groups = $kept ++ $own

        if ($groups | is-empty) { json-delete [hooks $event] } else { json-set [hooks $event] $groups }
    }
}

export def link [cfg: record] {
    let settings = $nu.home-dir | path join .gemini settings.json

    json-merge $settings ([
        (json-set [privacy usageStatisticsEnabled] false)
        (json-set [telemetry enabled] false)
    ] ++ (guard-hooks $settings))
}
