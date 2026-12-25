use std/assert
use module.nu *

export const meta = {
    packages: {pacman: [nix], nix: [devenv nixfmt]}
    inputs: [~/.local/state/nix/profile/bin/devenv]
}

const DAEMON = "/usr/lib/systemd/system/nix-daemon.service"
const RESTART = "systemctl daemon-reload && systemctl try-restart nix-daemon.service"

export def link [cfg: record] {
    # dot apply --packages puts devenv in the nix profile, which may not be on PATH yet
    let devenv = which devenv | get --optional 0.path | default (xdg state nix profile bin devenv)
    let conf = open --raw config/nix.conf | lines
    assert ("use-xdg-base-directories = true" in $conf) "nix: the profile is not under the state dir, where devenv is looked for"
    assert ($conf | any { $in =~ '^experimental-features = .*\bnix-command\b.*\bflakes\b' }) "nix: without flakes the packages cannot be installed"

    [
        (file-copy config/nix.conf (xdg config nix nix.conf))
        (if (command-exists direnv) and ($devenv | path exists) {
            file-text (xdg config direnv direnvrc) $"(^$devenv direnvrc)\n"
        })
    ]
}

export def system [cfg: record] {
    if not ($DAEMON | path exists) { return [] }
    # KillMode=process: a restart spares running builds; it reloads first, the engine does only after the module
    let confs = [services/10-priority.conf services/20-download-buffer.conf]
    assert equal ($DAEMON | path basename) nix-daemon.service "nix: the drop-ins go to another unit than the one looked for"
    # systemd skips a key outside a section with a warning in the journal
    assert ($confs | all {|conf| open --raw $conf | str contains "[Service]\n" }) "nix: a drop-in without its [Service] section changes nothing"
    $confs | each {|conf| dropin nix-daemon.service $conf --then [sh -c $RESTART] }
}
