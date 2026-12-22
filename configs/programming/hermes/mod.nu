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
    # inputs re-plan the hooks when the guard appears after planning, pick up servers merged after this module ran, and
    # add the vllm provider once vllm's system part writes its socket (a user layer can run before it)
    # and an ollama gpu backend arriving, which changes whether ollama serves the long-context model; a profile's
    # profile.yaml, so its files are declared once its clone went through
    inputs: [$AGENT_GUARD_INPUT ~/.hermes/mcp-servers.json $SOCKET_UNIT ...$BACKEND_INPUTS ~/.hermes/profiles/*/profile.yaml]
}

export const options = {
    system_agent: {
        type: bool
        default: false
        doc: "An always-on Hermes session (profile system, unit hermes-system-agent) that drives the desktop and talks: SUPER+grave shows it, SUPER+ALT+a talks to it"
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
        # none: the Nous free tier needs a login Luca does not keep, so a fallback only adds a failed hop
        fallback_providers: []
    }
}

# Local whisper in, piper reading every answer aloud; ctrl+space (sent by SUPER+ALT+a) toggles recording.
def system-settings [cfg: record]: nothing -> record {
    {
        voice.auto_tts: true
        tts.provider: piper
        tts.piper.voice: $cfg.system_voice
        stt.provider: local
        stt.language: ""
        stt.local.model: $cfg.system_stt_model
    }
}

def homes []: nothing -> record {
    let default = $nu.home-dir | path join $HOME
    {default: $default, orchestrator: ($default | path join $ORCHESTRATOR), system: ($default | path join $SYSTEM)}
}

# A profile cloned from ~/.hermes; its own wrapper, since `profile alias` bakes in a venv path the next update removes.
# Its files only once the clone wrote profile.yaml: written earlier, they make the dir hermes refuses to clone into, and
# a failed create would never run again.
def profile [
    name: string, description: string, settings: record, remove: list<string>, mcp: record, skills: list<path>
]: nothing -> list<record> {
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
    let check = 'import sys, pm; sys.exit(0 if pm.venv_is_current(extras=sys.argv[1:]) else 1)'
    ($PYTHON | path exists) and (do { ^$PYTHON -I -c $check ...$REQUIRED_EXTRAS } | complete).exit_code == 0
}

# merges the key into each home's .env, keeping keys it does not own; locked secrets keep the live file
def anthropic-key [home: path]: nothing -> list<record> {
    let secret = secret-path keys hermes-anthropic.env
    let file = $home | path join .env

    if not (secret-is-plaintext $secret) {
        let live = file-raw $file null
        return (if $live != null { [(file-text $file $live --mode 600)] } else { [] })
    }

    let merged = env-file-load $file | merge (env-file-load $secret) | items {|k, v| $"($k)=($v)" } | str join "\n"

    [(file-text $file $"($merged)\n" --mode 600)]
}

def configure [home: path, settings: record, remove: list<string>, mcp: record]: nothing -> list<record> {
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
    let hooked = $hooks | items {|event, command| $command in ($have.hooks? | get --optional $event | default [] | get --optional command | default []) }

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

    {
        model_aliases.vllm: {model: $vllm.model, provider: custom, base_url: $VLLM_BASE_URL, api_key: null}
        providers.vllm: {base_url: $VLLM_BASE_URL, model: $vllm.model}
    }
}

# hermes offers ollama's long-context model only where llm/ollama pulls it
def ollama-settings [ollama: any]: nothing -> record {
    if $ollama == null or $ollama.enable? != true or not (models-pulled $ollama) { return {} }

    {
        model_aliases.ollama: {model: $LONG_CONTEXT, provider: custom, base_url: $OLLAMA_BASE_URL, api_key: null}
        providers.ollama: {base_url: $OLLAMA_BASE_URL, model: $LONG_CONTEXT}
    }
}

export def link [cfg: record] {
    let vllm = vllm-settings $cfg.deps?."llm/vllm"?
    let ollama = ollama-settings $cfg.deps?."llm/ollama"?
    let settings = settings $cfg | merge $vllm | merge $ollama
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
    let bg = $p.bg | condition-bg
    let raw_fg = $p.fg
    let accent = $p.c4 | accent-app
    let alt = $p.c5 | vivify 0.35 0.55
    let cool = $p.c6 | vivify 0.35 0.55
    let status = $bg | shade $SHADE_CHROME
    let current = $bg | shade $SHADE_CURRENT
    let fg = $raw_fg | readable-on $bg --ratio 7.0
    let dim = $fg | dim-toward $bg --ratio 2.6
    let urgent = $accent | semantic error $bg
    let good = $accent | semantic ok $bg
    let warn = $accent | semantic warn $bg
    let bad = mix $warn $urgent 0.5
    let added = mix $good [1.0 1.0 1.0] 0.88
    let removed = mix $urgent [1.0 1.0 1.0] 0.88
    let on = {|surface, colour, ratio| $colour | readable-on $surface --ratio $ratio | rgb-to-hex --prefix "#" }
    let hex = {|c| $c | rgb-to-hex --prefix "#" }

    let colors = [
        # no background key: the tui would paint it opaque through osc 11
        [banner_border (do $on $bg $accent 3.0)] [banner_title (do $on $bg $accent 4.5)]
        [banner_accent (do $on $bg $accent 4.5)] [banner_dim (do $hex $dim)] [banner_text (do $hex $fg)]
        [ui_accent (do $on $bg $accent 4.5)] [ui_label (do $on $bg $alt 4.5)] [ui_ok (do $on $bg $good 4.5)]
        [ui_error (do $on $bg $urgent 4.5)] [ui_warn (do $on $bg $warn 4.5)] [ui_tool (do $on $bg $accent 4.5)]
        [ui_thinking (do $hex $dim)]
        [diff_added (do $hex $added)] [diff_removed (do $hex $removed)]
        [diff_added_word (do $on $added $good 4.5)] [diff_removed_word (do $on $removed $urgent 4.5)]
        [syntax_string (do $on $bg $good 4.5)] [syntax_number (do $on $bg $cool 4.5)]
        [syntax_keyword (do $on $bg $accent 4.5)] [syntax_comment (do $hex $dim)] [prompt (do $hex $fg)]
        [input_rule (do $on $bg $accent 3.0)] [response_border (do $on $bg $accent 3.0)]
        [session_label (do $on $bg $alt 4.5)] [session_border (do $hex $dim)] [status_bar_bg (do $hex $status)]
        [status_bar_text (do $on $status $raw_fg 4.5)] [status_bar_strong (do $on $status $accent 4.5)]
        [status_bar_dim (do $on $status $raw_fg 2.4)] [status_bar_good (do $on $status $good 4.5)]
        [status_bar_warn (do $on $status $warn 4.5)] [status_bar_bad (do $on $status $bad 4.5)]
        [status_bar_critical (do $on $status $urgent 4.5)] [voice_status_bg (do $hex $status)]
        [selection_bg (do $hex $current)] [completion_menu_bg (do $hex $status)]
        [completion_menu_current_bg (do $hex $current)] [completion_menu_meta_bg (do $hex $status)]
        [completion_menu_meta_current_bg (do $hex $current)]
    ]

    [
        "# generated by configs/programming/hermes on every wallpaper switch, do not edit"
        $"name: ($SKIN)"
        'description: "Generated from the current wallpaper (wallust), do not hand-edit"'
        "colors:"
        ...($colors | each { $'  ($in.0): "($in.1)"' })
    ] | to text
}

export def theme [cfg: record, wallpaper: string] {
    let skin = skin
    if $skin == null { return [] }
    homes | values | where ($it | path exists) | each {|home| file-text ($home | path join skins $"($SKIN).yaml") $skin --generated }
}

# desktop/hyprland's reload: skipped without a session (the install's config stage), and keeps the shader
export def hypr-reload []: nothing -> nothing { reload }
