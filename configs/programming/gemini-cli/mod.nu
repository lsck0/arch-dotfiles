use std/assert
use module.nu *
use ../../desktop/idle-guards/mod.nu [AGENT_GUARD AGENT_GUARD_INPUT guard-hooks-merge]
use ../../core/wallust/scripts/editor.nu [editor-roles]
use ../../core/wallust/scripts/palette.nu [palette-rgb]

# after idle-guards: hooks go in once its agent-guard exists; as an input, the guard appearing re-plans them
export const meta = {
    deps: [desktop/idle-guards]
    packages: {pacman: [gemini-cli]}
    inputs: [$AGENT_GUARD_INPUT]
}

const THEME = "wallust"
# a tool approved at a prompt resumes the turn without BeforeAgent, so AfterTool re-arms (BeforeTool is rtk's)
const GUARD_EVENTS = {BeforeAgent: turn-start, AfterTool: turn-start, AfterAgent: turn-end, Notification: turn-end, SessionEnd: turn-end}

# Each guard event's hook groups: the ones others put there, then the guard's while it exists.
def guard-hooks [settings: path]: nothing -> list<record> {
    assert ("BeforeTool" not-in $GUARD_EVENTS) "gemini-cli: BeforeTool is rtk's hook, the merge would drop it with the guard"
    assert ([AfterAgent SessionEnd] | all {|event| ($GUARD_EVENTS | get $event) == turn-end }) "gemini-cli: a finished turn keeps the machine awake"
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

    let edits = [
        (json-set [privacy usageStatisticsEnabled] false)
        (json-set [telemetry enabled] false)
    ] ++ (guard-hooks $settings)
    assert equal ($edits.path | uniq) $edits.path "gemini-cli: a setting is written twice, the last one wins"
    # agent-rules, rtk and the theme verb write other keys of this file
    assert ($edits.path | all { ($in | length) > 1 }) $"gemini-cli: an edit replaces a whole top-level group: ($edits.path | to nuon)"

    json-merge $settings $edits
}

# A custom theme from the palette in gemini's own theme.json, kept out of settings.json; read when a session starts.
export def theme [cfg: record, wallpaper: string] {
    let p = palette-rgb gemini-cli
    if $p == null { return [] }

    let r = $p | editor-roles $p.bg
    assert ($r.bg =~ '^#[0-9A-Fa-f]{6}$') $"gemini-cli: its theme takes #rrggbb, not ($r.bg)"
    assert ($r.ok != $r.error) $"gemini-cli: a finished and a failed tool look the same, ($r.ok)"
    let theme = {
        name: $THEME, type: custom
        background: {primary: $r.bg, diff: {added: $r.diff_add, removed: $r.diff_delete}}
        text: {primary: $r.fg, secondary: $r.comment, link: $r.info, accent: $r.keyword}
        border: {default: $r.border}
        status: {success: $r.ok, warning: $r.warn, error: $r.error}
        ui: {comment: $r.comment, symbol: $r.builtin, active: $r.info, focus: $r.ok, gradient: [$r.function $r.keyword $r.string]}
    }

    [
        (file-text (xdg config gemini theme.json) $"($theme | to json --indent 2)\n" --generated)
        (json-merge ($nu.home-dir | path join .gemini settings.json) [(json-set [ui theme] $THEME)])
    ]
}
