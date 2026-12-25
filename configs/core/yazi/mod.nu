use module.nu *
use std/assert

export const meta = {deps: [core/wallust], packages: {pacman: [yazi]}}

export const options = {
    show_hidden: {
        type: bool
        default: false
        doc: "Show dotfiles"
        label: "Show hidden files"
        scope: user
    }
    sort_by: {
        type: string
        default: alphabetical
        doc: "File order in a directory"
        label: "Sort by"
        choices: [none mtime btime extension alphabetical natural size random]
        scope: user
    }
}

export def link [cfg: record] {
    assert ($cfg.sort_by in $options.sort_by.choices) $"yazi: no order ($cfg.sort_by)"
    let config = open --raw config/yazi.toml | text-render {SORT_BY: $cfg.sort_by, SHOW_HIDDEN: $cfg.show_hidden} | from toml
    assert equal $config.mgr.show_hidden $cfg.show_hidden "yazi: show_hidden is not where yazi reads it"
    let dir = xdg config yazi
    [
        (file-render config/yazi.toml ($dir | path join yazi.toml) {SORT_BY: $cfg.sort_by, SHOW_HIDDEN: $cfg.show_hidden})
        (files-into $dir config/keymap.toml)
    ]
}

export def theme [cfg: record, wallpaper: string] {
    let rendered = xdg cache wal colors-yazi.toml
    if not ($rendered | path exists) { return [] }
    let template = open --raw ../wallust/config/templates/colors-yazi.toml
    assert ($template =~ '\{\{\w+\}\}') "yazi: the theme's template takes no colour"
    assert ((open --raw ../wallust/config/wallust.toml) | str contains "/wal/colors-yazi.toml") $"yazi: wallust no longer writes ($rendered)"
    file-text (xdg config yazi theme.toml) (open --raw $rendered) --generated
}
