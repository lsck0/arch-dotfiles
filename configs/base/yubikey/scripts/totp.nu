#!/usr/bin/env -S nu --no-config-file

use std/assert

# The YubiKey OATH code of the one account matching <account> onto the clipboard; without one, the accounts.
def main [account?: string]: nothing -> nothing {
    if $account == null { exec ykman oath accounts list }

    if ($account | str starts-with "-") { error make {msg: $"totp: ($account) is an option, not an account"} }

    let code = ^ykman oath accounts code --single $account | str trim
    # an empty copy would replace the clipboard and look like a code
    if $code == "" { error make {msg: $"totp: the key gave no code for ($account)"} }
    if (which wl-copy | is-empty) { print $code; return }

    $code | ^wl-copy
    print $"totp: ($account) copied"
}
