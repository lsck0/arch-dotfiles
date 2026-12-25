use std/assert
use module.nu *

# serial: claude plugin and gemini extensions rewrite their files whole, outside the json lock
export const meta = {deps: [programming/claude], serial: true}

const URL = "https://github.com/JuliusBrussee/caveman.git"
const COMMIT = "1e91f1306d602d4ca23618701b1185575ae1869b" # v4.1.0, committed 2026-11-08
# else the claude cli writes failed telemetry events under ~/.claude on every call
const CLAUDE = [env DISABLE_TELEMETRY=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 claude]
const PROBE = "skills/caveman/SKILL.md"
# the plugin's own default when no config names one (src/hooks/caveman-config.js)
const MODE_DEFAULT = "caveman"

export const options = {
    default_mode: {
        type: string
        default: $MODE_DEFAULT
        doc: "Voice every agent session starts in: off for normal replies, manual for only after /caveman"
        label: "Default mode"
        choices: [off manual caveman ultracave megacave]
        scope: user
    }
}

def same-file [a: path, b: path]: nothing -> bool {
    assert ($a != $b) $"caveman: ($a) compared with itself is always the same"
    ($a | path exists) and ($b | path exists) and (open --raw $a | hash sha256) == (open --raw $b | hash sha256)
}

def claude-steps [dir: path, probe: path]: nothing -> list<any> {
    assert ($probe | str starts-with $"($dir)/") $"caveman: the steps wait for ($probe), which fetching ($dir) never makes"
    # claude records the full hash
    assert ($COMMIT =~ '^[0-9a-f]{40}$') $"caveman: ($COMMIT) is no full commit, the plugin would install on every apply"
    # the marketplace is the fetched checkout: before the fetch landed these wait instead of failing
    let plugins = $nu.home-dir | path join .claude plugins

    let installed = open-or-empty ($plugins | path join installed_plugins.json) | get --optional plugins."caveman@caveman"
        | default [] | any { $in.gitCommitSha? == $COMMIT }

    let market = open-or-empty ($plugins | path join known_marketplaces.json) | get --optional caveman
    let added = $market.installLocation? == $dir

    let steps = [
        (if $market != null and not $added { exec "caveman marketplace drop" [...$CLAUDE plugin marketplace remove caveman] })
        (exec "caveman marketplace" [...$CLAUDE plugin marketplace add $dir] --done=$added --requires $probe)
        # named by its commit as the gemini install; the undo calls claude bare, so with claude gone it counts as done
        (exec $"caveman claude plugin ($COMMIT | str substring 0..11)" [...$CLAUDE plugin install caveman@caveman]
            --done=$installed --undo [claude plugin uninstall caveman@caveman] --requires $probe)
    ]

    let names = $steps | compact | get target
    assert equal ($names | uniq) $names "caveman: two steps under one name share one record"
    $steps
}

# Links the fetched checkout: gemini's own `extensions install <url>` trips its simple-git on GIT_CONFIG_SYSTEM.
def gemini-step [dir: path, probe: path]: nothing -> record {
    # gemini records the source as given
    assert ($dir | str starts-with "/") $"caveman: gemini would record the relative source ($dir), linked again on every apply"
    let ext = $nu.home-dir | path join .gemini extensions caveman
    let meta = open-or-empty ($ext | path join .gemini-extension-install.json)
    (exec "caveman gemini link" [gemini extensions link $dir --consent]
        --done=($meta.type? == "link" and $meta.source? == $dir) --undo [gemini extensions uninstall caveman] --requires $probe)
}

# Copilot reads ~/.agents/skills: each skill of the pinned checkout linked there, nothing fetched from npm.
def copilot-links [dir: path]: nothing -> list<record> {
    let skills = glob ($dir | path join skills * SKILL.md) | path dirname | sort
    let names = $skills | path basename
    assert (($names | is-empty) or "caveman" in $names) $"caveman: ($COMMIT) carries no caveman skill, only ($names | str join ' ')"
    $skills | each {|skill| file-link $skill ($nu.home-dir | path join .agents skills ($skill | path basename)) }
}

export def link [cfg: record] {
    let dir = xdg data caveman
    let probe = $dir | path join $PROBE
    let hermes = $nu.home-dir | path join .hermes skills productivity caveman SKILL.md
    let modes = $options.default_mode.choices
    assert ($MODE_DEFAULT in $modes) $"caveman: the plugin's default ($MODE_DEFAULT) cannot be chosen"
    assert ($cfg.default_mode in $modes) $"caveman: no voice is called ($cfg.default_mode)"
    assert equal ($hermes | path split | last 2) ($PROBE | path split | last 2) "caveman: hermes' copy is compared with another skill"
    assert ("programming/claude" in $meta.deps) "caveman: its plugin steps would run before claude is set up"

    [
        (fetch-git $URL $COMMIT $dir)
        # the user config every harness's hook reads; a repo's .caveman.json or CAVEMAN_DEFAULT_MODE still wins
        (if $cfg.default_mode != $MODE_DEFAULT {
            json-merge (xdg config caveman config.json) [(json-set [defaultMode] $cfg.default_mode)]
        })
        (if (command-exists claude) { claude-steps $dir $probe })
        (if (command-exists gemini) { gemini-step $dir $probe })
        (if (command-exists node) and (command-exists hermes) {
            (exec "caveman hermes" [node ($dir | path join installer install.js) --only hermes --non-interactive]
                --done=(same-file $probe $hermes) --requires $probe)
        })
        (if (command-exists copilot) { copilot-links $dir })
    ]
}
