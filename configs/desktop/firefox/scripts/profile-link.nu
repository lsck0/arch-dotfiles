#!/usr/bin/env -S nu --no-config-file
# links a profile firefox made itself; the unit has no DOTFILES outside a uwsm session

use std/assert

const DOT = path self ../../../../scripts/dot.nu
const MODULE = path self ../mod.nu

def main []: nothing -> nothing {
    # mirrors mod.nu HOME_DIR and its profiles parsing; a standalone hook cannot import the module
    assert (open --raw $MODULE | str contains 'const HOME_DIR = ".config/mozilla/firefox"') "profile-link: mod.nu's profiles moved"
    let ini = $nu.home-dir | path join .config mozilla firefox profiles.ini
    if not ($ini | path exists) { return }

    let bare = open --raw $ini | lines | parse "Path={path}" | get path
        | each {|p| $ini | path dirname | path join $p }
        | where {|dir| ($dir | path exists) and not ($dir | path join user.js | path exists) }
    if ($bare | is-empty) { return }

    assert equal ($bare | uniq) $bare "profile-link: profiles.ini lists one dir twice"
    ^$DOT apply --user desktop/firefox
}
