use module.nu *
use std/assert

export const meta = {inputs: [~/sync/password-store/.gpg-id], owner_packages: {pacman: [pass]}}

export def link [cfg: record] {
    if not (owner-unlocked) { return [] }
    let synced = $nu.home-dir | path join sync password-store
    let fpr = (profile-load).gpg_fingerprint
    # git-crypt's repo would be the wrong home for it: syncthing carries the store
    assert not ($synced | str starts-with $env.DOTFILES) $"pass: ($synced) lies in the public checkout"
    assert ($fpr =~ '^[0-9A-F]{40}$') $"pass: ($fpr | to nuon) starts no store"

    # the store and its .gpg-id are syncthing's: dot never runs `pass init` there, a half-synced folder would fork it
    if not ($synced | path join .gpg-id | path exists) {
        log-info $"pass: ($synced) has no .gpg-id yet; it arrives with syncthing, or start a store with: pass init ($fpr)"
    }

    # pass, browserpass and passff read the store from PASSWORD_STORE_DIR, so ~/.password-store needs no link
    file-text (xdg config environment.d pass.conf) $"PASSWORD_STORE_DIR=($synced)\n"
}
