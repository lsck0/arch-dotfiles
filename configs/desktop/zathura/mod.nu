use module.nu *
use ../../core/wallust/scripts/font.nu [font-load]

# zathurarc's synctex-editor-command runs sioyek's synctex-edit
export const meta = {deps: [latex/sioyek], packages: {pacman: [zathura zathura-pdf-mupdf]}}

# gdbus on a window closed since the names were listed
const CLOSED = 'ServiceUnknown|NoReply'
const SOURCE_TIMEOUT_S = 5

export def theme [cfg: record, wallpaper: string] {
    let font = font-load
    let dest = xdg config zathura zathurarc

    [
        (file-render config/zathurarc $dest {CACHE: (xdg cache), FONT: $font.family, UI_SIZE: $font.ui_size} --generated)
        (step config-source)
    ]
}

export def config-source []: nothing -> nothing {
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
