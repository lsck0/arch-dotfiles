use module.nu *
use ../../desktop/idle-guards/mod.nu [AGENT_GUARD AGENT_GUARD_INPUT guard-hooks-merge]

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
    let current = open-or-empty $settings | get --optional hooks | default {}
    let wanted = if not ($guard | path exists) { {} } else {
        $GUARD_EVENTS | items {|event, action|
            {$event: [{hooks: [{type: command, name: agent-guard, command: $"($guard) ($action)"}]}]}
        } | into record
    }
    let merged = guard-hooks-merge $current $wanted

    $GUARD_EVENTS | columns | each {|event|
        if $event in $merged { json-set [hooks $event] ($merged | get $event) } else { json-delete [hooks $event] }
    }
}

export def link [cfg: record] {
    let settings = $nu.home-dir | path join .gemini settings.json

    json-merge $settings ([
        (json-set [privacy usageStatisticsEnabled] false)
        (json-set [telemetry enabled] false)
    ] ++ (guard-hooks $settings))
}
