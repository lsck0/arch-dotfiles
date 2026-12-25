use std/assert
use module.nu *

# serial: rtk init rewrites the agents' settings whole, outside the json lock; inputs re-plan once an agent appears
export const meta = {
    deps: [programming/claude]
    packages: {pacman: [rtk]}
    serial: true
    inputs: [/usr/bin/hermes /usr/bin/gemini /usr/bin/copilot]
}

# the hook's entry in the settings file, not the hook script, tells a patch that never landed
def hooked [file: path, marker: string]: nothing -> bool {
    assert ($marker | is-not-empty) $"rtk: every file holds an empty marker, ($file) would count as hooked"
    try { open --raw $file | str contains $marker } catch { false }
}

export def link [cfg: record] {
    let home = $nu.home-dir
    assert ([hermes gemini copilot] | all {|agent| $"/usr/bin/($agent)" in $meta.inputs }) "rtk: an agent installed later never gets its hook"
    assert ("programming/claude" in $meta.deps) "rtk: claude's settings would be merged over the hook rtk writes"
    assert $meta.serial "rtk: init rewrites whole settings files while another module merges into them"
    let claude = hooked ($home | path join .claude settings.json) "rtk hook claude"
    let gemini = hooked ($home | path join .gemini settings.json) "rtk-hook-gemini"

    [
        # --auto-patch: unattended, the prompts default to no; installed agents only, base/xdg links their dirs only then
        (if (command-exists hermes) {
            (exec rtk-hermes [rtk init -g --auto-patch --agent hermes] --creates ($home | path join .hermes plugins rtk-rewrite)
                --undo [rtk init -g --agent hermes --uninstall])
        })
        (if (command-exists copilot) {
            (exec rtk-copilot [rtk init -g --auto-patch --copilot] --creates ($home | path join .copilot hooks rtk-rewrite.json)
                --undo [rtk init -g --copilot --uninstall])
        })
        # no undo for these two: uninstalling removes GEMINI.md whole and programming/claude's RTK.md
        (if (command-exists gemini) { exec rtk-gemini [rtk init -g --auto-patch --gemini] --done=$gemini })
        # --hook-only: RTK.md is programming/claude's copy, which rtk's stock text would replace; the patch's backup goes
        (exec rtk-claude [sh -c 'rtk init -g --auto-patch --agent claude --hook-only && rm -f -- "$1"' sh
            ($home | path join .claude settings.json.bak)] --done=$claude)
    ]
}
