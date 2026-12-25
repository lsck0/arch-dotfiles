# no std/assert: this file is loaded into my own shell's scope
def tor-route [route: string@[tor direct]] {
    if $env.DOTFILES? == null { error make {msg: "tor-route: DOTFILES is not set, log in again"} }
    let toggle = $env.DOTFILES | path join scripts toggles toggle-route.nu
    if not ($toggle | path exists) { error make {msg: $"tor-route: no ($toggle)"} }
    ^$toggle $route
}

alias toroff = tor-route direct
alias toron = tor-route tor
