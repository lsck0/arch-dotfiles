use std/assert
use module.nu *
use ../../core/wallust/scripts/palette.nu [accent-app hex-to-rgb mix readable-on rgb-to-hex semantic]

export const meta = {packages: {pacman: [gh-dash gh-enhance-bin]}}

const SELECTED_MIX = 0.12

# The theme verb and link render the same file, so neither sees the other's write as drift.
def config-render []: nothing -> record {
    let base = open config/config.yml
    assert ("colors" not-in $base.theme) "gh-dash: config.yml sets colours the palette replaces"
    let titles = [prSections issuesSections notificationsSections] | each {|group| $base | get $group | get title }
    assert ($titles | all { ($in | uniq | length) == ($in | length) }) $"gh-dash: two sections of one view share a title: ($titles | to nuon)"
    let p = palette-load

    let merged = if $p == null { $base } else {
        let c = $p | update cells { str lowercase }
        let bg = $c.bg | hex-to-rgb
        let accent = $c.c4 | hex-to-rgb
        (assert ([$c.fg $c.bg $c.c0 $c.c4 $c.c8] | all { $in =~ '^#[0-9a-f]{6}$' })
            $"gh-dash: palette-load let a slot through that is no colour: ($c | to nuon)")
        assert ($SELECTED_MIX > 0) "gh-dash: the selected row looks like every other"
        assert ($SELECTED_MIX < 0.5) $"gh-dash: a selection mixed by ($SELECTED_MIX) is nearer the accent than the background its text is read on"
        let status = {|role| $accent | accent-app | semantic $role $bg | readable-on $bg | rgb-to-hex --prefix "#" | str lowercase }

        $base | upsert theme.colors {
            text: {primary: $c.fg, secondary: $c.c4, inverted: $c.bg, faint: $c.c8, warning: (do $status warn), success: (do $status ok)}
            background: {selected: (mix $bg $accent $SELECTED_MIX | rgb-to-hex --prefix '#')}
            border: {primary: $c.c4, secondary: $c.c8, faint: $c.c0}
        }
    }

    assert ($base | columns | all { $in in $merged }) "gh-dash: colouring the config dropped a part of it"
    file-text (xdg config gh-dash config.yml) ($merged | to yaml)
}

export def link [cfg: record] {
    [(shell-aliases gh-dash) (config-render)]
}

export def theme [cfg: record, wallpaper: string] {
    config-render
}
