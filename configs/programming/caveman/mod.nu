use module.nu *

# serial: claude plugin and gemini extensions rewrite their files whole, outside the json lock
export const meta = {deps: [programming/claude], serial: true}

const URL = "https://github.com/JuliusBrussee/caveman.git"
const COMMIT = "1e91f1306d602d4ca23618701b1185575ae1869b" # v4.1.0, committed 2026-11-08
const SKILLS_CLI = "skills@1.7.6"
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

def has [cmd: string]: nothing -> bool {
    which $cmd | is-not-empty
}

def json-load [file: path]: nothing -> record {
    if ($file | path exists) { open $file } else { {} }
}

def same-file [a: path, b: path]: nothing -> bool {
    ($a | path exists) and ($b | path exists) and (open --raw $a | hash sha256) == (open --raw $b | hash sha256)
}

def claude-steps [dir: path, probe: path]: nothing -> list<any> {
    # the marketplace is the fetched checkout: before the fetch landed these wait instead of failing
    let plugins = $nu.home-dir | path join .claude plugins
    let installed = json-load ($plugins | path join installed_plugins.json) | get --optional plugins."caveman@caveman"
        | default [] | any { $in.gitCommitSha? == $COMMIT }
    let market = json-load ($plugins | path join known_marketplaces.json) | get --optional caveman
    let added = $market.installLocation? == $dir
    [
        (if $market != null and not $added { exec "caveman marketplace drop" [...$CLAUDE plugin marketplace remove caveman] })
        (exec "caveman marketplace" [...$CLAUDE plugin marketplace add $dir] --done=$added --requires $probe)
        # named by its commit as the gemini install; the undo calls claude bare, so with claude gone it counts as done
        (exec $"caveman claude plugin ($COMMIT | str substring 0..11)" [...$CLAUDE plugin install caveman@caveman]
            --done=$installed --undo [claude plugin uninstall caveman@caveman] --requires $probe)
    ]
}

# A link to the fetched checkout, so a commit bump reaches gemini with the fetch. Not `extensions install <url>`: gemini
# 0.71.1 clones with GIT_CONFIG_SYSTEM set in its own safe env, which its bundled simple-git then refuses
# ("Use of "GIT_CONFIG_SYSTEM" is not permitted"). An earlier git install is the orphaned `caveman gemini <commit>`
# step, whose undo uninstalls it before the link goes in.
def gemini-step [dir: path, probe: path]: nothing -> record {
    let ext = $nu.home-dir | path join .gemini extensions caveman
    let meta = json-load ($ext | path join .gemini-extension-install.json)
    (exec "caveman gemini link" [gemini extensions link $dir --consent]
        --done=($meta.type? == "link" and $meta.source? == $dir) --undo [gemini extensions uninstall caveman] --requires $probe)
}

export def link [cfg: record] {
    let dir = xdg data caveman
    let probe = $dir | path join $PROBE
    let hermes = $nu.home-dir | path join .hermes skills productivity caveman SKILL.md
    let copilot = $nu.home-dir | path join .agents skills caveman SKILL.md
    [
        (fetch-git $URL $COMMIT $dir)
        # the user config every harness's hook reads; a repo's .caveman.json or CAVEMAN_DEFAULT_MODE still wins
        (if $cfg.default_mode != $MODE_DEFAULT {
            json-merge (xdg config caveman config.json) [(json-set [defaultMode] $cfg.default_mode)]
        })
        (if (has claude) { claude-steps $dir $probe })
        (if (has gemini) { gemini-step $dir $probe })
        (if (has node) and (has hermes) {
            (exec "caveman hermes" [node ($dir | path join installer install.js) --only hermes --non-interactive]
                --done=(same-file $probe $hermes) --requires $probe)
        })
        (if (has copilot) and (has npx) {
            (exec "caveman copilot" [npx -y $SKILLS_CLI add $dir --skill "*" -a github-copilot -g --yes]
                --done=(same-file $probe $copilot) --network --requires $probe)
        })
    ]
}
