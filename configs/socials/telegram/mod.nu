use module.nu *
use std/assert

export const meta = {
    doc: "Telegram Desktop, recolored live from the wal palette"
    deps: [core/wallust]
    packages: {pacman: [imagemagick libarchive telegram-desktop]}
}

const PALETTE_RENDERED = "colors-telegram.tdesktop-palette"
# a stable path in Telegram's own data dir: applied once from there (README.md), Telegram watches it and reloads
const THEME_FILE = "wallust.tdesktop-theme"
# the palette's key whose colour the chat background takes: a bare palette leaves Telegram's own green pattern
const BACKGROUND_KEY = "windowBg"

# Zips the palette and a plain tiled.png, which repeats to paint the chat background in the palette's colour.
export def theme-build [rendered: path, dest: path]: nothing -> nothing {
    assert ($dest | str ends-with ".tdesktop-theme") $"theme-build: Telegram opens ($dest) as a plain file"
    assert ($rendered != $dest) $"theme-build: ($dest) onto its own palette"
    let text = open --raw $rendered
    let color = $text | lines | parse --regex '^(?<k>\w+): (?<c>#[0-9A-Fa-f]{6});' | where k == $BACKGROUND_KEY
        | get --optional 0.c

    if $color == null { error make {msg: $"telegram: ($rendered) has no plain ($BACKGROUND_KEY) colour"} }

    tmp-dir-run {|stage|
        $text | save ($stage | path join colors.tdesktop-theme)
        ^magick -size 8x8 $"xc:($color)" ($stage | path join tiled.png)
        do { cd $stage; ^bsdtar --format zip -cf theme.zip colors.tdesktop-theme tiled.png }
        # Telegram makes its data dir on first start: a fresh install themes it before then
        mkdir ($dest | path dirname)
        # in place, not renamed over: Telegram's watcher follows the file it applied
        open --raw ($stage | path join theme.zip) | save --force $dest
    }
}

export def theme [cfg: record, wallpaper: string] {
    let rendered = xdg cache wal $PALETTE_RENDERED
    if not ($rendered | path exists) { return [] }
    let dest = xdg data TelegramDesktop $THEME_FILE
    let decls = [(step theme-build $rendered $dest --key (open --raw $rendered | hash sha256) --creates $dest)]
    assert equal $decls.0.creates $dest "theme: a deleted theme file would never come back"
    $decls
}
