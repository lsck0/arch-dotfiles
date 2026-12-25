use module.nu *
use std/assert
use ../firefox/mod.nu [mozilla-profile-create mozilla-profiles mozilla-chrome-font]

export const meta = {
    packages: {pacman: [thunderbird]}
    inputs: ["~/.config/thunderbird/profiles.ini"]
}

# thunderbird keeps its profiles under the XDG config dir (since 156)
def profiles-ini []: nothing -> path {
    let ini = xdg config thunderbird profiles.ini
    # ~/.config of the input is the same dir where XDG_CONFIG_HOME is unset
    let inputs = $meta.inputs | each { str replace "~/.config/" "/" }
    assert ($inputs | any {|input| $ini | str ends-with $input }) $"thunderbird: a new profile in ($ini) would not rerun the module"
    $ini
}

export def link [cfg: record] {
    if (which thunderbird | is-empty) { return [] }

    let ini = profiles-ini
    if not ($ini | path exists) { return [(step profile-create)] }
    let chrome = open --raw config/userChrome.css
    assert ($chrome | str contains '@import url("colors.css")') "thunderbird: userChrome.css never loads the palette"
    assert ($chrome | str contains '@import url("dotfiles-font.css")') "thunderbird: userChrome.css never loads the font"
    let colors = xdg cache wal colors-thunderbird.css

    mozilla-profiles $ini | each {|dir|
        [
            (file-copy config/userChrome.css ($dir | path join chrome userChrome.css))
            (file-link $colors ($dir | path join chrome colors.css))
        ]
    }
}

export def profile-create [] {
    let ini = profiles-ini
    assert equal ($ini | path basename) profiles.ini $"thunderbird: its first start writes no ($ini)"
    mozilla-profile-create thunderbird $ini
}

# user.js's ui.systemUsesDarkTheme tracks the palette: content under a light wallust theme is not told it is dark
export def theme [cfg: record, wallpaper: string] {
    if (which thunderbird | is-empty) { return [] }

    let font = mozilla-chrome-font
    let p = palette-load
    let dark = if $p != null and $p.light == "1" { 0 } else { 1 }

    assert ($font | str contains "--rtk-chrome-font-size:") "thunderbird: userChrome.css reads a size nothing sets"
    assert ($font | str contains "--rtk-chrome-font:") "thunderbird: userChrome.css reads a font variable nothing sets"

    mozilla-profiles (profiles-ini) | each {|dir|
        let user = file-render config/user.js ($dir | path join user.js) {DARK: $dark} --generated
        assert ($user.content | str contains $'"ui.systemUsesDarkTheme", ($dark))') $"thunderbird: content is not told DARK=($dark)"
        assert ($user.content !~ '@[A-Z_]+@') "thunderbird: user.js keeps a placeholder, thunderbird stops reading there"
        [
            (file-text ($dir | path join chrome dotfiles-font.css) $font --generated)
            $user
        ]
    }
}
