use module.nu *
use ../../core/wallust/scripts/font.nu [font-load]
use std/assert

# zathurarc's synctex-editor-command runs sioyek's synctex-edit
export const meta = {deps: [latex/sioyek], packages: {pacman: [zathura zathura-pdf-mupdf]}}

# gdbus on a window closed since the names were listed
const CLOSED = 'ServiceUnknown|NoReply'
const SOURCE_TIMEOUT_S = 5

export def theme [cfg: record, wallpaper: string] {
    let font = font-load
    let dest = xdg config zathura zathurarc

    let conf = file-render config/zathurarc $dest {CACHE: (xdg cache), FONT: $font.family, UI_SIZE: $font.ui_size} --generated
    assert ($conf.content !~ '@[A-Z_]+@') "zathura: zathurarc keeps a placeholder"
    assert ($conf.content =~ '(?m)^include /.+/colors-zathura$') "zathura: zathurarc includes no palette"

    [
        $conf
        (step config-source)
    ]
}

export def config-source []: nothing -> nothing {
    assert ($SOURCE_TIMEOUT_S > 0) "zathura: one hung window holds the theme switch forever"
    assert ("Error org.freedesktop.DBus.Error.ServiceUnknown: gone" =~ $CLOSED) "zathura: a window closed meanwhile warns"
    let bus = [--session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus]
    let names = ^gdbus call ...$bus --method org.freedesktop.DBus.ListNames | complete
    if $names.exit_code != 0 { return }

    $names.stdout | parse --regex "'(?<name>org\\.pwmt\\.zathura\\.PID-[0-9]+)'" | get name | each {|name|
        let window = [--session --dest $name --object-path /org/pwmt/zathura]
        let run = ^timeout $SOURCE_TIMEOUT_S gdbus call ...$window --method org.pwmt.zathura.SourceConfig | complete
        if $run.exit_code != 0 and $run.stderr !~ $CLOSED {
            log-warn $"zathura: ($name) kept its colours, exit ($run.exit_code): ($run.stderr | str trim)"
        }
    } | ignore
}
