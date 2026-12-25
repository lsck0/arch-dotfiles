use std/assert
use module.nu *

# install: its verb runs again right after the install pass brought its packages, before config
export const meta = {
    phase: install
    packages: {
        pacman: [age age-plugin-yubikey ccid git-crypt libfido2 openssh pam-u2f pcsclite usbutils yubikey-manager yubikey-personalization]
    }
}

def secrets-arrived []: nothing -> bool { glob (system-secret "**" "*") --no-dir | is-not-empty }

export def secrets-issue-clear []: nothing -> nothing {
    assert ($SECRETS_ISSUE | str starts-with "/etc/issue.d/") $"secrets-issue-clear: ($SECRETS_ISSUE) is no login banner"
    rm --force $SECRETS_ISSUE
}

export def system [cfg: record] {
    # pcscd hands every reader's card to whoever passes, and the udev rule every hid device it matches
    let polkit = open --raw config/pcsc.rules
    assert ($polkit | str contains 'subject.isInGroup("wheel")') "yubikey: any login could reach the key's smart card"
    let udev = open --raw config/70-yubikey-hidraw.rules
    assert ($udev | str contains 'ATTRS{idVendor}=="1050"') "yubikey: the rule opens hid devices of other vendors"
    assert ($udev | str contains 'MODE="0660"') "yubikey: the key's hid device is open to every login"
    [
        (polkit-rules config/pcsc.rules --name 50-pcsc-wheel.rules)
        (udev-rules config/70-yubikey-hidraw.rules --action=change --subsystem-match=hidraw)
        (unit-enable pcscd.socket --now)
        (if (secrets-arrived) and ($SECRETS_ISSUE | path exists) { step secrets-issue-clear })
    ]
}

export def link [cfg: record] {
    let ssh = $nu.home-dir | path join .ssh

    # ssh tries id_ed25519_sk by default, after the agent's keys; a copy, ssh rejects a key file others can read
    let secrets = secret-path keys yubikey

    # a stub and its public key by serial (glob's order is the directory's); the lowest enrolled serial is the default
    let key = glob ($secrets | path join "ssh-*") | where {|f| not ($f | str ends-with ".pub") } | sort
        | each {|stub| {stub: $stub, pub: ($"config/($stub | path basename).pub" | path expand)} }
        | where { $in.pub | path exists } | get --optional 0

    if $key != null {
        assert (($key.stub | path basename) =~ '^ssh-\d+$') $"yubikey: ($key.stub) is not named after a serial number"
        assert ($key.stub != $key.pub) $"yubikey: ($key.stub) is both halves of the key"
        assert (open --raw $key.pub | str starts-with "sk-ssh-ed25519@openssh.com ") $"yubikey: ($key.pub) is no security key's public half"
    }
    let committed = glob config/ssh-*.pub | where {|f| open --raw $f | str contains "PRIVATE KEY" }
    assert ($committed | is-empty) $"yubikey: a private key under a public name: ($committed | str join ' ')"

    [
        (if (profile-has secrets) and $key != null and (secret-is-plaintext $key.stub) {
            [
                (file-copy $key.stub ($ssh | path join id_ed25519_sk) --mode 600)
                (file-copy $key.pub ($ssh | path join id_ed25519_sk.pub))
            ]
        })
        (link-commands scripts/totp.nu)
    ]
}
