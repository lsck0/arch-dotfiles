use std/assert
use module.nu *
use ../../core/wallust/scripts/palette.nu *
use ../../desktop/idle-guards/mod.nu [AGENT_GUARD AGENT_GUARD_INPUT guard-hook]
use ../../desktop/hyprland/mod.nu [reload]
use ../../llm/ollama/mod.nu [models-pulled BACKEND_INPUTS]
use ../../llm/ollama/scripts/ollama-ensure-models.nu [LONG_CONTEXT OLLAMA_PORT]
use ../../llm/vllm/mod.nu [served SOCKET_UNIT VLLM_PORT]

# after caveman and rtk: the orchestrator profile is a one-time clone of ~/.hermes, which they fill with skills
export const meta = {
    deps: [programming/caveman programming/rtk desktop/idle-guards desktop/hyprland llm/vllm llm/ollama]
    packages: {pacman: [herdr-bin hermes-agent hermes-agent-desktop]}
    # each may appear after this module was planned: the idle guard its hooks call, servers other modules merge, vllm's
    # socket (its system part can run after this user layer), an ollama gpu backend, which decides whether ollama serves
    # the long-context model, and a profile's profile.yaml, whose files are declared once its clone went through
    inputs: [$AGENT_GUARD_INPUT ~/.hermes/mcp-servers.json $SOCKET_UNIT ...$BACKEND_INPUTS ~/.hermes/profiles/*/profile.yaml]
}

export const options = {
    system_agent: {
        type: bool
        default: false
        doc: ("An always-on Hermes session (profile system, unit hermes-system-agent) that drives the desktop and talks: "
            + "SUPER+grave shows it, SUPER+ALT+a talks to it")
        label: "System agent"
        scope: machine
    }
    model: {type: string, default: "claude-sonnet-5-5", doc: "The model every session starts on", label: "Model", scope: user}
    delegation_model: {type: string, default: "claude-sonnet-5-5", doc: "The model subagents run on", label: "Subagent model", scope: user}
    system_voice: {type: string, default: "en_US-lessac-medium", doc: "Piper voice the system agent answers in", label: "System agent voice"}
    system_stt_model: {type: string, default: "small", doc: "Local whisper model the system agent hears with", label: "System agent speech model"}
}

const HOME = ".hermes"
const ORCHESTRATOR = "profiles/orchestrator"
const SYSTEM = "profiles/system"
const SYSTEM_UNIT = "hermes-system-agent.service"
const PYTHON = "/opt/hermes-agent/venv/bin/python"
const SKIN = "wallust"
const VLLM_BASE_URL = $"http://127.0.0.1:($VLLM_PORT)/v1"
const VLLM_KEYS = [model_aliases.vllm providers.vllm]
# ollama's openai endpoint
const OLLAMA_BASE_URL = $"http://127.0.0.1:($OLLAMA_PORT)/v1"
const OLLAMA_KEYS = [model_aliases.ollama providers.ollama]
const ORCHESTRATOR_SETTINGS = {compression.threshold_tokens: 500000}
const REQUIRED_EXTRAS = [anthropic audio-io stt-whisper piper]
# CMake 4 raises every project's policy version to this; 3.15 is the first with CMP0090
const CMAKE_POLICY_MINIMUM = "CMAKE_POLICY_VERSION_MINIMUM=3.15"

const GUARD_EVENTS = {
    pre_llm_call: turn-start
    post_llm_call: turn-end
    on_session_end: turn-end
    subagent_start: subagent-start
    subagent_stop: subagent-stop
}

def settings [cfg: record]: nothing -> record {
    {
        display.interface: tui
        model.default: $cfg.model
        model.provider: anthropic
        delegation.provider: anthropic
        delegation.model: $cfg.delegation_model
        # the tui has no hold-to-talk, only a start/stop toggle key
        voice.record_key: "ctrl+space"
        # unanswered, the consent dialog blocks the first prompt; offer_version must match hermes' OFFER_VERSION
        telemetry.shared_metrics.enabled: false
        telemetry.shared_metrics.send: false
        telemetry.shared_metrics.offer_version: 2
        # none: the Nous free tier needs a login I do not keep, so a fallback only adds a failed hop
        fallback_providers: []
    }
}

# Local whisper in, piper reading every answer aloud; ctrl+space (sent by SUPER+ALT+a) toggles recording.
def system-settings [cfg: record]: nothing -> record {
    let voice = {
        voice.auto_tts: true
        tts.provider: piper
        tts.piper.voice: $cfg.system_voice
        stt.provider: local
        stt.language: ""
        stt.local.model: $cfg.system_stt_model
    }
    # a provider reads only the section of its own name
    assert ($"tts.($voice."tts.provider").voice" in $voice) $"hermes: no voice for the tts provider ($voice."tts.provider")"
    assert ($"stt.($voice."stt.provider").model" in $voice) $"hermes: no model for the stt provider ($voice."stt.provider")"
    $voice
}

def homes []: nothing -> record {
    let default = $nu.home-dir | path join $HOME
    let homes = {default: $default, orchestrator: ($default | path join $ORCHESTRATOR), system: ($default | path join $SYSTEM)}
    # hermes finds a profile by the name of its dir
    assert equal ($homes.orchestrator | path basename) orchestrator "hermes: the orchestrator's dir is another profile's"
    assert equal ($homes.system | path basename) system "hermes: the system agent's dir is another profile's"
    $homes
}

# A profile cloned from ~/.hermes; its own wrapper, since `profile alias` bakes in a venv path the next update removes.
# Its files only once the clone wrote profile.yaml: written earlier, they make the dir hermes refuses to clone into, and
# a failed create would never run again.
def profile [
    name: string, description: string, settings: record, remove: list<string>, mcp: record, skills: list<path>
]: nothing -> list<record> {
    assert ($name != default) "hermes: the default home is no clone of itself"
    assert ($name =~ '^[a-z]+$') $"hermes: the wrapper's sh would split or expand the name ($name)"
    let skill_names = $skills | path basename
    assert equal ($skill_names | uniq) $skill_names $"hermes: two skills share a name in ($name)"
    let home = homes | get $name
    let cloned = $home | path join profile.yaml
    [
        (exec $"($name)-create" [hermes profile create $name --clone --no-alias --description $description] --creates $cloned)
        (file-text ($nu.home-dir | path join .local bin $"hermes-($name)") $"#!/bin/sh\nexec hermes -p ($name) \"$@\"\n" --mode "755")
        (if ($cloned | path exists) {
            [
                ($skills | each {|dir| file-link $dir ($home | path join skills ($dir | path basename)) })
                (configure $home $settings $remove $mcp)
                (anthropic-key $home)
            ]
        })
    ]
}

# The system agent's profile, voice, unit and hyprland binds, only where the option is on.
def system-agent [settings: record, voice: record, remove: list<string>, mcp: record, skills: list<path>]: nothing -> list<record> {
    let socket = "tmux -L system-agent "
    assert ($voice | columns | all { $in not-in $settings }) "hermes: a voice setting hides one every profile gets"
    assert (open --raw $"services/($SYSTEM_UNIT)" | str contains $socket) $"hermes: ($SYSTEM_UNIT) runs on another tmux socket"
    assert (open --raw config/hypr-system-agent.lua | str contains $socket) "hermes: the binds reach another tmux socket than the unit's"

    [
        (profile system "System agent: always on, drives the desktop, talks." ($settings | merge $voice) $remove $mcp $skills)
        (link-commands scripts/hermes-system-agent.sh)
        (unit-file $"services/($SYSTEM_UNIT)" --enable --now)
        (file-copy config/hypr-system-agent.lua (xdg config hypr dropins system_agent.lua) --then (then-step hypr-reload))
    ]
}

# Whether pm's own check finds the venv in step with uv.lock (each package update rewrites it) and the extras in it.
# Not `pm status`: it prints the latest receipt of any kind, a plugin check's too, which names no extras.
def extras-current []: nothing -> bool {
    assert ($REQUIRED_EXTRAS | is-not-empty) "hermes: without a required extra every venv counts as current"
    assert ($REQUIRED_EXTRAS | all { $in !~ '^-' }) $"hermes: pm would read an extra as a flag: ($REQUIRED_EXTRAS | str join ' ')"
    let check = 'import sys, pm; sys.exit(0 if pm.venv_is_current(extras=sys.argv[1:]) else 1)'
    ($PYTHON | path exists) and (do { ^$PYTHON -I -c $check ...$REQUIRED_EXTRAS } | complete).exit_code == 0
}

# merges the key into each home's .env, keeping keys it does not own; locked secrets keep the live file
def anthropic-key [home: path]: nothing -> list<record> {
    let secret = secret-path keys hermes-anthropic.env
    let file = $home | path join .env
    assert ($home in (homes | values)) $"hermes: the api key would land outside hermes' homes, in ($home)"
    assert ($secret | str contains "/secrets/keys/") $"hermes: the api key is read from ($secret), which is not encrypted"

    if not (secret-is-plaintext $secret) {
        let live = file-raw $file null
        return (if $live != null { [(file-text $file $live --mode 600)] } else { [] })
    }

    let merged = env-file-load $file | merge (env-file-load $secret) | items {|k, v| $"($k)=($v)" } | str join "\n"

    [(file-text $file $"($merged)\n" --mode 600)]
}

def configure [home: path, settings: record, remove: list<string>, mcp: record]: nothing -> list<record> {
    let keys = $settings | columns
    # configure.py removes last, so such a key is never there and the step runs on every apply
    assert ($remove | all { $in not-in $keys }) $"hermes: a key is both set and removed: ($remove | str join ' ')"
    assert ($keys ++ $remove | all { $in =~ '^\w+(\.\w+)*$' }) $"hermes: a key that splits into an empty part: ($keys ++ $remove | str join ' ')"
    let guard_commands = open --raw ../../desktop/idle-guards/scripts/agent-guard.nu
    (assert ($GUARD_EVENTS | values | all {|action| $guard_commands | str contains $'def "main ($action)"' })
        "hermes: a hook calls an agent-guard command that does not exist")
    let guard = $nu.home-dir | path join $AGENT_GUARD
    let hooks = if ($guard | path exists) { $GUARD_EVENTS | items {|event, action| {$event: $"($guard) ($action)"} } | into record } else { {} }
    let have = open-or-empty ($home | path join config.yaml)
    # through a mode-600 file, not argv: the mcp specs carry the gated servers' bearer headers
    let input = $home | path join .dot-configure.json

    # a server dropped from mcp-servers.json is removed only if the last input set it; hand-added ones stay
    let gone = try { open $input | get mcp | columns } catch { [] }
        | where $it not-in ($mcp | columns) and $it in ($have.mcp_servers? | default {} | columns)

    let mcp = $gone | each {|name| {$name: null} } | into record | merge $mcp
    let want = {settings: $settings, remove: $remove, skin: $SKIN, hooks: $hooks, mcp: $mcp}
    let set = $settings | items {|key, value| ($have | get --optional ($key | split row "." | into cell-path)) == $value }
    let hooked = $hooks | items {|event, command|
        $command in ($have.hooks? | get --optional $event | default [] | get --optional command | default [])
    }

    # a guard hook left from when the guard existed keeps hermes calling a deleted script
    let stale = $have.hooks? | default {} | values | compact | flatten
        | any {|h| ($h | guard-hook) and $h.command? not-in ($hooks | values) }

    let removed = $remove | each {|key| ($have | get --optional ($key | split row "." | into cell-path)) == null }
    let served = $mcp | items {|name, spec| ($have.mcp_servers? | get --optional $name) == $spec }
    let current = $set ++ $removed ++ $hooked ++ $served ++ [($have.display?.skin? == $SKIN) (not $stale)] | all { $in }

    [
        (file-text $input ($want | to json --raw) --mode 600 --generated)
        (exec $"configure ($home)" [env $"HERMES_HOME=($home)" $PYTHON scripts/configure.py $input] --done=$current)
    ]
}

# hermes gets a vllm provider only where llm/vllm installed its socket
def vllm-settings [vllm: any]: nothing -> record {
    if not (served $vllm) { return {} }

    let settings = {
        model_aliases.vllm: {model: $vllm.model, provider: custom, base_url: $VLLM_BASE_URL, api_key: null}
        providers.vllm: {base_url: $VLLM_BASE_URL, model: $vllm.model}
    }
    assert equal ($settings | columns | sort) ($VLLM_KEYS | sort) "hermes: what vllm sets is not what its removal clears"
    $settings
}

# hermes offers ollama's long-context model only where llm/ollama pulls it
def ollama-settings [ollama: any]: nothing -> record {
    if $ollama == null or $ollama.enable? != true or not (models-pulled $ollama) { return {} }

    let settings = {
        model_aliases.ollama: {model: $LONG_CONTEXT, provider: custom, base_url: $OLLAMA_BASE_URL, api_key: null}
        providers.ollama: {base_url: $OLLAMA_BASE_URL, model: $LONG_CONTEXT}
    }
    assert equal ($settings | columns | sort) ($OLLAMA_KEYS | sort) "hermes: what ollama sets is not what its removal clears"
    $settings
}

export def link [cfg: record] {
    # cfg.deps holds only the modules meta.deps names: one missing there reads as switched off
    assert (["llm/vllm" "llm/ollama"] | all { $in in $meta.deps }) "hermes: a model server this module reads is not among its deps"
    assert (["programming/caveman" "programming/rtk"] | all { $in in $meta.deps }) "hermes: the one-time clone would miss the skills they add"
    assert ($VLLM_PORT != $OLLAMA_PORT) $"hermes: vllm and ollama are both asked on port ($VLLM_PORT)"
    assert ($VLLM_KEYS | all { $in not-in $OLLAMA_KEYS }) "hermes: dropping one model server drops the other's keys"
    let vllm = vllm-settings $cfg.deps?."llm/vllm"?
    let ollama = ollama-settings $cfg.deps?."llm/ollama"?
    let settings = settings $cfg | merge $vllm | merge $ollama
    assert ($ORCHESTRATOR_SETTINGS | columns | all { $in not-in $settings }) "hermes: the orchestrator's own setting hides an option"
    let remove = (if ($vllm | is-empty) { $VLLM_KEYS } else { [] }) ++ (if ($ollama | is-empty) { $OLLAMA_KEYS } else { [] })
    # the owner's skills name his machine: only once the secrets are unlocked
    let roots = if (profile-has secrets) and (owner-unlocked) { [configs/secrets/skills] } else { [] }
    let skills = $roots | each {|root| skill-dirs ($env.DOTFILES | path join $root) } | flatten
    let home = homes | get default
    let mcp = open-or-empty ($home | path join mcp-servers.json)

    [
        # only when out of step: pm mistakes packaged tools for missing ones
        # python-olm's sdist builds libolm, whose export(PACKAGE) writes ~/.cmake/packages unless CMP0090 is NEW
        (exec required-extras [env $CMAKE_POLICY_MINIMUM hermes pm install ...($REQUIRED_EXTRAS | each {|e| [--extra $e] } | flatten)]
            --done=(extras-current) --network)
        (profile orchestrator "Orchestrator. Not for interactive chat." ($settings | merge $ORCHESTRATOR_SETTINGS) $remove $mcp $skills)
        (configure $home $settings $remove $mcp)
        (anthropic-key $home)
        (if $cfg.system_agent { system-agent $settings (system-settings $cfg) $remove $mcp $skills })
    ]
}

def skin []: nothing -> any {
    let p = palette-rgb "hermes skin"
    if $p == null { return null }
    let roles = $p | app-roles
    let bg = $roles.bg
    let raw_fg = $p.fg
    let accent = $roles.accent
    let status = $bg | shade $SHADE_CHROME
    let current = $bg | shade $SHADE_CURRENT
    let fg = $raw_fg | readable-on $bg --ratio 7.0
    let dim = $fg | dim-toward $bg
    let bad = mix $roles.warn $roles.error 0.5
    let added = mix $roles.ok $WHITE 0.88
    let removed = mix $roles.error $WHITE 0.88
    let on = {|surface, colour, ratio| $colour | readable-on $surface --ratio $ratio }

    let colors = [
        # no background key: the tui would paint it opaque through osc 11
        [banner_border (do $on $bg $accent 3.0)] [banner_title $roles.primary]
        [banner_accent $roles.primary] [banner_dim $dim] [banner_text $fg]
        [ui_accent $roles.primary] [ui_label $roles.alt] [ui_ok (do $on $bg $roles.ok 4.5)]
        [ui_error (do $on $bg $roles.error 4.5)] [ui_warn (do $on $bg $roles.warn 4.5)] [ui_tool $roles.primary]
        [ui_thinking $dim]
        [diff_added $added] [diff_removed $removed]
        [diff_added_word (do $on $added $roles.ok 4.5)] [diff_removed_word (do $on $removed $roles.error 4.5)]
        [syntax_string (do $on $bg $roles.ok 4.5)] [syntax_number $roles.cool]
        [syntax_keyword $roles.primary] [syntax_comment $dim] [prompt $fg]
        [input_rule (do $on $bg $accent 3.0)] [response_border (do $on $bg $accent 3.0)]
        [session_label $roles.alt] [session_border $dim] [status_bar_bg $status]
        [status_bar_text (do $on $status $raw_fg 4.5)] [status_bar_strong (do $on $status $accent 4.5)]
        [status_bar_dim (do $on $status $dim $ACCENT_RATIO)] [status_bar_good (do $on $status $roles.ok 4.5)]
        [status_bar_warn (do $on $status $roles.warn 4.5)] [status_bar_bad (do $on $status $bad 4.5)]
        [status_bar_critical (do $on $status $roles.error 4.5)] [voice_status_bg $status]
        [selection_bg $current] [completion_menu_bg $status]
        [completion_menu_current_bg $current] [completion_menu_meta_bg $status]
        [completion_menu_meta_current_bg $current]
    ]

    let names = $colors | each { $in.0 }
    assert equal ($names | uniq) $names "hermes: the skin sets a colour twice"

    [
        "# generated by configs/programming/hermes on every wallpaper switch, do not edit"
        $"name: ($SKIN)"
        'description: "Generated from the current wallpaper (wallust), do not hand-edit"'
        "colors:"
        ...($colors | each { $'  ($in.0): "($in.1 | rgb-to-hex --prefix "#")"' })
    ] | to text
}

export def theme [cfg: record, wallpaper: string] {
    let skin = skin
    if $skin == null { return [] }
    let written = $skin | from yaml
    # config.yaml's display.skin picks a skin by the name inside the file
    assert equal $written.name $SKIN "hermes: the skin file carries another name than the config asks for"
    assert ($written.colors | values | all { $in =~ '^#[0-9A-Fa-f]{6}$' }) "hermes: a skin colour is no #rrggbb"
    assert ($written.colors.banner_text != $written.colors.selection_bg) "hermes: selected text vanishes in the selection"
    homes | values | where ($it | path exists) | each {|home| file-text ($home | path join skins $"($SKIN).yaml") $skin --generated }
}

# desktop/hyprland's reload: skipped without a session (the install's config stage), and keeps the shader
export def hypr-reload []: nothing -> nothing { reload }
