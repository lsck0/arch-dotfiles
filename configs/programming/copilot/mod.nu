use std/assert
use module.nu *
use ../../desktop/idle-guards/mod.nu [AGENT_GUARD AGENT_GUARD_INPUT]

# after idle-guards: guard hooks only once its agent-guard exists; as an input the guard appearing re-plans them
export const meta = {
    deps: [desktop/idle-guards]
    packages: {pacman: [github-copilot-cli]}
    inputs: [$AGENT_GUARD_INPUT]
}

export const options = {
    model: {type: string, default: "claude-sonnet-5.5", doc: "The model every session starts on", label: "Model", scope: user}
}

# PascalCase events get the snake_case session_id the guard keys on; an approved tool resumes unprompted, so all re-arm
const GUARD_EVENTS = {
    UserPromptSubmit: turn-start PreToolUse: turn-start PostToolUse: turn-start Stop: turn-end Notification: turn-end
    SessionEnd: turn-end SubagentStart: subagent-start SubagentStop: subagent-stop
}

export def link [cfg: record] {
    let home = $nu.home-dir | path join .copilot
    let guard = $nu.home-dir | path join $AGENT_GUARD
    let guard_commands = open --raw ../../desktop/idle-guards/scripts/agent-guard.nu
    let actions = $GUARD_EVENTS | values | uniq
    (assert ($actions | all {|action| $guard_commands | str contains $'def "main ($action)"' })
        $"copilot: agent-guard lacks one of ($actions | str join ' ')")
    assert ("turn-end" in $actions) "copilot: a turn starts the guard and nothing ends it"
    let hooks = $GUARD_EVENTS | items {|event, action| {$event: [{type: command, command: $"($guard) ($action)", timeout: 10}]} }

    [
        (json-merge ($home | path join settings.json) [(json-set [model] $cfg.model) (json-set [theme] "default")])
        # pacman updates copilot: its own updater would keep every version it fetched under ~/.cache/copilot/pkg
        (file-text (xdg config environment.d copilot.conf) "COPILOT_AUTO_UPDATE=false\n")
        # its own file in copilot's hook dir, next to rtk's
        (if ($guard | path exists) {
            file-text ($home | path join hooks agent-guard.json) ({version: 1, hooks: ($hooks | into record)} | to json --indent 2)
        })
    ]
}
