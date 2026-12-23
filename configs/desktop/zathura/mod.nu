use module.nu *
use ../../core/wallust/scripts/font.nu [font-load]

# zathurarc's synctex-editor-command runs sioyek's synctex-edit
export const meta = {deps: [latex/sioyek], packages: {pacman: [zathura zathura-pdf-mupdf]}}

# gdbus on a window closed since the names were listed
const CLOSED = 'ServiceUnknown|NoReply'

export def theme [cfg: record, wallpaper: string] {
    let font = font-load
    let dest = xdg config zathura zathurarc

    [
        (file-render config/zathurarc $dest {CACHE: (xdg cache), FONT: $font.family, UI_SIZE: $font.ui_size} --generated)
        (step config-source)
    ]
}

export def config-source []: nothing -> nothing {
    let names = ^gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus --method org.freedesktop.DBus.ListNames | complete
    if $names.exit_code != 0 { return }

    $names.stdout | parse --regex "'(?<name>org\\.pwmt\\.zathura\\.PID-[0-9]+)'" | get name | each {|name|
        ^timeout 5 gdbus call --session --dest $name --object-path /org/pwmt/zathura --method org.pwmt.zathura.SourceConfig | complete
        | if $in.exit_code != 0 and $in.stderr !~ $CLOSED { log-warn $"zathura: ($name) kept its colours, exit ($in.exit_code): ($in.stderr | str trim)" }
    } | ignore
}
