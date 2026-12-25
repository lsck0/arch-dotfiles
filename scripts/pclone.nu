#!/usr/bin/env -S nu --no-config-file

use std/assert
const SCRIPTS = path self | path expand | path dirname
use ($SCRIPTS | path join lib repository.nu) [repository-url repository-name]

const PROJECTS = "projects"
const COLOR_ERROR = "1"

def popup-fail [message: string]: nothing -> nothing {
    assert ($message != "") "popup-fail: an empty popup waits for a key"
    ^gum style --foreground $COLOR_ERROR $message
    input ""
    exit 1
}

# Clone a git url or user/repo into ~/projects with submodules and open it in the multiplexer.
def main []: nothing -> nothing {
    let typed = try { ^gum input --prompt "\u{276f} " --placeholder "git url or user/repo" --width 60 } catch { "" }
    if $typed == "" { return }

    let url = repository-url $typed
    if $url == null { popup-fail "need a full URL or user/repo" }
    assert ($url != null) $"pclone: popup-fail went on without a url for ($typed)"
    let name = repository-name $url
    let dest = $nu.home-dir | path join $PROJECTS $name
    if ($dest | path exists) { popup-fail $"($dest) already exists" }

    assert (not ($dest | path exists)) $"pclone: popup-fail went on over ($dest)"
    assert (($dest | path dirname) == ($nu.home-dir | path join $PROJECTS)) $"pclone: ($dest) is not directly in ($PROJECTS)"

    try {
        ^gum spin --title $"cloning ($name)..." -- git clone --recurse-submodules $url $dest
    } catch { popup-fail "clone failed" }

    if ($env.TMUX? | is-not-empty) {
        let session = $name | str replace --all --regex '[.:]' '_'
        if (do { ^tmux has-session -t $"=($session)" } | complete).exit_code != 0 {
            ^tmux new-session -d -s $session -c $dest
        }
        ^tmux switch-client -t $"=($session)"
    } else if ($env.HERDR_SESSION? | is-not-empty) or ($env.HERDR_ENV? | is-not-empty) {
        ^herdr-open $dest $name
    } else {
        print $">>> cloned to ($dest)"
        input ""
    }
}
