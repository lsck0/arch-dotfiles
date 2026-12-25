use module.nu *
use std/assert

export const meta = {deps: [core/wallust], packages: {pacman: [btop]}}

export const options = {
    accent: {
        type: string
        default: c4
        doc: "Palette slot for titles, highlights and the selection"
        label: "Accent colour"
        choices: [c1 c2 c3 c4 c5 c6]
        apply: live
        scope: user
    }
    update_ms: {
        type: int
        default: 500
        doc: "Milliseconds between samples"
        label: "Update interval (ms)"
        min: 100
        scope: user
    }
    temp_scale: {
        type: string
        default: celsius
        doc: "Unit of the temperature readouts"
        label: "Temperature unit"
        choices: [celsius fahrenheit kelvin rankine]
        scope: user
    }
}

export def link [cfg: record] {
    assert ($cfg.temp_scale in $options.temp_scale.choices) $"btop: no temperature unit ($cfg.temp_scale)"
    let conf = file-render config/btop.conf (xdg config btop btop.conf) {UPDATE_MS: $cfg.update_ms, TEMP_SCALE: $cfg.temp_scale}
    assert ($conf.content | str contains $"update_ms = ($cfg.update_ms)") "btop: btop.conf lost its interval"
    assert not ($conf.content =~ '@[A-Z_]+@') "btop: btop.conf holds a placeholder without a value"
    $conf
}

export def apply [cfg: record] {
    theme $cfg ""
}

export def theme [cfg: record, wallpaper: string] {
    let p = palette-load
    if $p == null { return [] }
    assert ($cfg.accent in $p) $"btop: the palette has no slot ($cfg.accent)"
    let accent = $p | get $cfg.accent

    let slots = {
        main_bg: $p.bg main_fg: $p.fg title: $accent hi_fg: $accent selected_bg: $accent selected_fg: $p.bg
        inactive_fg: $p.c8 graph_text: $p.fg meter_bg: $p.c8 proc_misc: $p.c6
        # one hairline for every box, as the shell outlines its surfaces
        cpu_box: $p.c8 mem_box: $p.c8 net_box: $p.c8 proc_box: $p.c8 div_line: $p.c8
        temp_start: $p.c2 temp_mid: $p.c3 temp_end: $p.c1
        cpu_start: $p.c4 cpu_mid: $p.c5 cpu_end: $p.c1
        free_start: $p.c2 free_mid: $p.c6 free_end: $p.c4
        used_start: $p.c3 used_mid: $p.c1 used_end: $p.c1
        available_start: $p.c6 available_mid: $p.c4 available_end: $p.c5
        cached_start: $p.c5 cached_mid: $p.c4 cached_end: $p.c6
        download_start: $p.c6 download_mid: $p.c4 download_end: $p.c5
        upload_start: $p.c5 upload_mid: $p.c1 upload_end: $p.c3
        process_start: $p.c4 process_mid: $p.c6 process_end: $p.c2
    }

    let bad = $slots | items {|key, value| if $value !~ '^#[0-9A-Fa-f]{6}$' { $key } } | compact
    assert equal $bad [] "btop: no colour in these theme keys"
    # btop leaves a graph with a missing stop uncoloured
    let graphs = $slots | columns | parse --regex '^(?<graph>\w+)_(?<stop>start|mid|end)$' | group-by graph | values
    assert ($graphs | all { ($in | length) == 3 }) "btop: a graph without its start, mid or end colour"
    let text = $slots | items {|key, value| $'theme[($key)]="($value)"' } | str join "\n"

    file-text (xdg config btop themes pywal.theme) $"($text)\n" --generated
}
