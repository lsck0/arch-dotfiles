use std/assert
use module.nu *

# after hermes, whose orchestrator clone must not find its dir; inputs re-plan once hermes, gemini or copilot appear
export const meta = {
    deps: [programming/claude programming/rtk programming/hermes]
    inputs: [~/.hermes/profiles/orchestrator ~/.hermes/profiles/system /usr/bin/hermes /usr/bin/gemini /usr/bin/copilot]
}

const RULES = "config/MACHINE.md"
# hermes' stock identity line, kept in front of the rule since SOUL.md replaces it whole
const HERMES_SOUL = ("You are Hermes Agent, built by Nous Research. Be direct: match the length of your reply to the "
    + "weight of the ask: a one-line question gets a one-line answer, and finished work gets a short report of what "
    + "changed, what's verified, and what's left, never a replay of the process. No filler (\"Great question,\" \"I'd be "
    + "happy to\"), no restating the request back, no re-summarizing what you already said, no narrating tool calls the "
    + "user can see. Plain claims over adjectives; when unsure, say so plainly. Agree because it's right, not because "
    + "the user said it. Depth is earned: give it when the user asks for detail, teaches, or the stakes demand it, not "
    + "by default.")

export def link [cfg: record] {
    # the rules name the owner's machine and repos
    if not (profile-has secrets) { return [] }
    let rules = open --raw $RULES
    let hermes = $nu.home-dir | path join .hermes
    # only claude follows an @import; the other harnesses get this text as it is
    assert ($rules !~ '(?m)^@\S') $"agent-rules: ($RULES) imports a file only claude would read"
    assert ($HERMES_SOUL !~ '\s{2}|\n') "agent-rules: HERMES_SOUL's wrapped parts do not join into one line"

    # the orchestrator and system profiles are clones made once, so each gets its own copy
    let souls = if (command-exists hermes) {
        [orchestrator system] | each {|p| $hermes | path join profiles $p } | where ($it | path exists) | prepend $hermes
    } else { [] }

    [
        # claude: imported by the CLAUDE.md programming/claude writes
        (files-into ($nu.home-dir | path join .claude) $RULES)
        # gemini: a second context file next to rtk's GEMINI.md; base/xdg links ~/.gemini only with gemini installed
        (if (command-exists gemini) {
            [
                (files-into ($nu.home-dir | path join .gemini) $RULES)
                (json-merge ($nu.home-dir | path join .gemini settings.json) [
                    (json-set [context fileName] [GEMINI.md ($RULES | path basename)])
                ])
            ]
        })
        # copilot's one global file, which rtk init also wrote: the rule plus the same rtk note claude reads
        (if (command-exists copilot) {
            file-text ($nu.home-dir | path join .copilot copilot-instructions.md) $"($rules)\n(open --raw ../claude/config/RTK.md)"
        })
        ($souls | each {|dir| file-text ($dir | path join SOUL.md) $"($HERMES_SOUL)\n\n($rules)" })
    ]
}
