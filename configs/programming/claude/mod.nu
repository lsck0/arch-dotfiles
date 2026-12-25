use module.nu *
use ../../desktop/idle-guards/mod.nu [AGENT_GUARD AGENT_GUARD_INPUT guard-hooks-merge]

# after idle-guards: guard hooks only once its agent-guard exists (a dep outside the platform's groups is dropped)
export const meta = {
    deps: [desktop/idle-guards]
    packages: {pacman: [claude-code claude-desktop-extra]}
    backup: {secrets: true}
    # planned before idle-guards runs on a fresh install: the guard appearing re-plans the hooks; MACHINE.md appearing or
    # going (programming/agent-rules, which runs after this) re-plans CLAUDE.md's import of it
    inputs: [$AGENT_GUARD_INPUT ~/.claude/MACHINE.md]
}

export const options = {
    model: {type: string, default: "claude-opus-5-5", doc: "The model every session starts on", label: "Model", scope: user}
    effort: {
        type: string
        default: medium
        doc: "Reasoning effort of that model"
        label: "Effort"
        choices: [low medium high xhigh max]
        scope: user
    }
    voice: {type: bool, default: true, doc: "Voice dictation, hold to talk", label: "Voice", scope: user}
    remote_control: {
        type: bool
        default: false
        doc: ("Every session registers with the remote-control relay at start. It needs Claude's feature flags, so on, "
            + "DO_NOT_TRACK is lifted for claude and usage telemetry is sent; off, telemetry is off")
        label: "Remote control"
    }
}

# Credentials agent file tools never read; whole-file secrets only, so ~/.claude, ~/.hermes and ~/sync stay readable
const SECRET_READS_REPO = ["configs/secrets/keys/**" ".git/git-crypt/**" ".git/modules/**/git-crypt/**"]

# the lab's service-account tokens (core/nas)
const SECRET_READS_ABSOLUTE = ["/mnt/labtokens/**"]

const SECRET_READS_HOME = [
    ".ssh/id_*" ".gnupg/**" ".config/sops/age/**" ".config/gh/**" ".config/rclone/**" ".config/containers/auth.json"
    ".config/docker/config.json" ".config/git/forgejo-credentials" ".config/tea/config.yml" ".config/sccache/config"
    ".config/task/sync.taskrc" ".config/task/calendar.env" ".config/obs-studio/basic/profiles/*/service.json"
    ".netrc" ".pgpass" ".local/share/pgpass" ".kube/config" ".local/state/homelab/read-login" ".claude/.credentials.json"
    ".local/state/syncthing/key.pem" ".local/state/syncthing/https-key.pem" ".local/state/syncthing/config.xml"
    ".local/share/caido/secrets.db*" ".local/share/msf4/rpc.env" ".local/share/msf4/database.yml"
    # Claude Code's MCP bearer headers, the veracrypt vault's mount, ModrinthApp's account tokens
    ".claude.json" "vault/**" ".local/share/ModrinthApp/app.db*"
]

# under ~/.<agent> and base/xdg's link target ~/.local/share/<agent>; .env* takes hermes' .env.bak-<time> copies along;
# mcp-servers.json and each profile's .dot-configure.json carry the gated MCP servers' bearer headers
const SECRET_READS_AGENT = [
    "hermes/.env*" "hermes/**/.env*" "hermes/auth.json" "hermes/**/auth.json" "hermes/mcp-servers.json"
    "hermes/.dot-configure.json" "hermes/**/.dot-configure.json" "gemini/gemini-credentials.json"
]

# a repo's .identity (scripts/identity/envrc), wherever identity-init put it
const SECRET_READS_IDENTITY = [
    env claude-token copilot-token zsh_history claude/.credentials.json hermes/.env* hermes/auth.json ssh/** gnupg/**
    gh/** aws/** stackit/** terraform/** docker/** containers/** kube/** helm/** chromium/**
]

const ACCOUNT_KEYS = [oauthAccount userID hasCompletedOnboarding lastOnboardingVersion]
# Claude Desktop's look from the wallust palette, loaded by every session through CLAUDE_CODE_PLUGIN_DIRS
const LOOK_MOD = "config/mods/wallust-look"

def look-dir []: nothing -> path { xdg data claude mods wallust-look }

# every file of the mod, relative to it, so a new hook or asset is copied without a list to keep
def look-files []: nothing -> list<path> {
    glob ($LOOK_MOD | path join "**" "*") --no-dir | path relative-to ($env.PWD | path join $LOOK_MOD) | sort
}

# Per machine: it holds credentials, so a new machine logs in itself instead of being seeded.
def backup-dir []: nothing -> path { host-file (secret-path keys claude) }

# `//` is an absolute path in a permission rule, `~/` the home dir.
def secret-reads-deny []: nothing -> list<string> {
    let absolute = ($SECRET_READS_REPO | each {|glob| $env.DOTFILES | path join $glob }) ++ $SECRET_READS_ABSOLUTE
    let agent = $SECRET_READS_AGENT | each {|glob| [$".($glob)" $".local/share/($glob)"] } | flatten
    let home = $SECRET_READS_HOME ++ $agent ++ ($SECRET_READS_IDENTITY | each {|glob| $"**/.identity/($glob)" })

    ($absolute | each {|path| $"Read\(/($path)\)" }) ++ ($home | each {|glob| $"Read\(~/($glob)\)" })
}

# A granted permission prompt resumes the turn without a new prompt, so every tool call re-arms the guard.
const GUARD_EVENTS = {
    UserPromptSubmit: turn-start PreToolUse: turn-start PostToolUse: turn-start Stop: turn-end StopFailure: turn-end
    SessionEnd: turn-end Notification: turn-end SubagentStart: subagent-start SubagentStop: subagent-stop
}

const NOTIFICATION_MATCHER = "idle_prompt|permission_prompt|agent_needs_input|elicitation_dialog"

def guard-hooks [guard: path]: nothing -> record {
    if not ($guard | path exists) { return {} }

    $GUARD_EVENTS | items {|event, action|
        let entry = {hooks: [{type: command, command: $"($guard) ($action)"}]}
        {$event: [(if $event == Notification { {matcher: $NOTIFICATION_MATCHER} | merge $entry } else { $entry })]}
    } | into record
}

export def link [cfg: record] {
    let settings = home .claude settings.json
    let current = open-or-empty $settings | get --optional hooks | default {}
    let creds = home .claude .credentials.json
    let backup = backup-dir
    let restore = (secret-is-plaintext ($backup | path join credentials.json)) and not ($creds | path exists)

    let machine_import = if (home .claude MACHINE.md | path exists) { "@MACHINE.md\n\n" } else { "" }

    [
        # the wrapper that drops the session's DO_NOT_TRACK, only where remote control wants the feature flags
        (if $cfg.remote_control { shell-aliases claude })
        # MACHINE.md's import only while programming/agent-rules has written it: off, its group dropped or a login
        # without the secrets capability leaves no dangling import
        (file-text (home .claude CLAUDE.md) $"($machine_import)(open --raw config/CLAUDE.md)")
        (files-into (home .claude) config/RTK.md config/keybindings.json)
        (look-files | each {|f| file-copy ($LOOK_MOD | path join $f) (look-dir | path join $f) })
        (json-merge $settings [
            (json-set [env CLAUDE_CODE_PLUGIN_DIRS] (look-dir))
            (json-set [remoteControlAtStartup] $cfg.remote_control)
            (json-set [model] $cfg.model)
            (json-set [voice] {enabled: $cfg.voice, mode: hold})
            ...(if $cfg.remote_control {
                # remote control needs the feature flags that DO_NOT_TRACK and DISABLE_TELEMETRY switch off
                [(json-set [env DO_NOT_TRACK] "0") (json-delete [env DISABLE_TELEMETRY])]
            } else {
                [(json-delete [env DO_NOT_TRACK]) (json-set [env DISABLE_TELEMETRY] "1")]
            })
            (json-set [permissions deny] (secret-reads-deny))
            (json-set [env DISABLE_ERROR_REPORTING] "1")
            (json-set [env CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY] "1")
            (json-set [attribution] {commit: "", pr: ""})
            # ~80 l-* skills overflow the default 1% of the context, and the listing drops their descriptions
            (json-set [skillListingBudgetFraction] 0.04)
            (json-set [modelSettings $cfg.model effortLevel] $cfg.effort)
            (json-set [hooks] (guard-hooks-merge $current (guard-hooks (home $AGENT_GUARD))))
            # login via credentials.json only: settings.json is shared into every identity
            (json-delete [env CLAUDE_CODE_OAUTH_TOKEN])
        ])
        (if $restore { exec claude-login [install -Dm600 ($backup | path join credentials.json) $creds] --creates $creds })
        (account-merge $restore $backup)
        # an interrupted atomic write of ~/.claude.json leaves its temp copy, account config included, in $HOME; the
        # user manager's start removes them, before any session writes one
        (file-text (xdg config user-tmpfiles.d claude-json-tmp.conf) $"r (home .claude.json.tmp.*)\n")
    ]
}

# Declared every run (the backup's only on restore): keys declared only while missing get deleted by the next run.
def account-merge [restore: bool, backup: path]: nothing -> any {
    let file = home .claude.json
    let current = open-or-empty $file | select --optional ...$ACCOUNT_KEYS
    let saved = if $restore { open ($backup | path join account.json) } else { {} }

    # a logged-in account skips the first-run walk: its one choice, the theme, is the theme verb's
    let account = $current | merge $saved
        | if ($in | get --optional oauthAccount) != null { upsert hasCompletedOnboarding true } else { $in }

    let keys = $ACCOUNT_KEYS | where {|k| ($account | get --optional $k) != null }

    if ($keys | is-empty) { return null }

    json-merge $file ($keys | each {|k| {$k: ($account | get $k)} } | into record)
}

export def theme [cfg: record, wallpaper: string] {
    let p = palette-load
    if $p == null { return [] }
    let wal = xdg cache wal colors.json

    [
        # the ansi themes paint panels in a text slot, mid-grey on some palettes: both take Claude's own rgb theme
        (json-merge (home .claude settings.json) [(json-set [theme] (if $p.light == "1" { "light" } else { "dark" }))])
        # what the look mod paints from, at session start and on each rewrite: wal's own background, foreground and sixteen colours
        (file-text (look-dir | path join palette.json) $"(open $wal | select special colors | to json --indent 2)\n" --generated)
    ]
}

export def backup [cfg: record]: nothing -> nothing {
    let creds = home .claude .credentials.json

    if not ($creds | path exists) {
        error make {msg: $"no ($creds), run claude and log in first"}
    }

    let dir = backup-dir
    mkdir $dir
    ^install -m600 $creds ($dir | path join credentials.json)

    open (home .claude.json) | select --optional ...$ACCOUNT_KEYS | to json --indent 2 | $"($in)\n" | save --force ($dir | path join account.json)
}
