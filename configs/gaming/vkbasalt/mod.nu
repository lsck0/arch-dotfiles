use module.nu *
use std/assert

export const meta = {packages: {pacman: [lib32-vkbasalt vkbasalt]}}

export const options = {
    sharpness: {
        type: float
        default: 0.4
        doc: "Contrast adaptive sharpening strength, vkBasalt.conf casSharpness"
        label: "Sharpness"
        min: 0.0
        max: 1.0
        step: 0.05
        scope: user
    }
    enable_on_launch: {
        type: bool
        default: true
        doc: "Effects on from a game's start; Home toggles them"
        label: "On at launch"
        scope: user
    }
}

export def link [cfg: record] {
    # vkBasalt reads casSharpness with stof, so nu's float has to stay a plain decimal
    assert (($cfg.sharpness | into string) =~ '^\d+(\.\d+)?$') $"link: sharpness ($cfg.sharpness)"
    let file = file-render config/vkBasalt.conf (xdg config vkBasalt vkBasalt.conf) {
        SHARPNESS: $cfg.sharpness, ENABLE_ON_LAUNCH: (if $cfg.enable_on_launch { "True" } else { "False" })
    }

    assert ($file.content !~ '@[A-Z_]+@') "link: vkBasalt.conf keeps a placeholder"
    $file
}
