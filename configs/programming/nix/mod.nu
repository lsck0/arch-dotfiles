use module.nu *

export const meta = {
    packages: {pacman: [nix], nix: [devenv nixfmt]}
    inputs: [~/.nix-profile/bin/devenv]
}

const DAEMON = "/usr/lib/systemd/system/nix-daemon.service"
const RESTART = "systemctl daemon-reload && systemctl try-restart nix-daemon.service"

export def link [cfg: record] {
    # dot apply --packages puts devenv in the nix profile, which may not be on PATH yet
    let devenv = which devenv | get --optional 0.path | default ($nu.home-dir | path join .nix-profile bin devenv)

    [
        (file-copy config/nix.conf (xdg config nix nix.conf))
        (if (which direnv | is-not-empty) and ($devenv | path exists) {
            file-text (xdg config direnv direnvrc) $"(^$devenv direnvrc)\n"
        })
    ]
}

export def system [cfg: record] {
    if not ($DAEMON | path exists) { return [] }
    # KillMode=process: a restart spares running builds; it reloads first, the engine does only after the module
    [
        (dropin nix-daemon.service services/10-priority.conf --then [sh -c $RESTART])
        (dropin nix-daemon.service services/20-download-buffer.conf --then [sh -c $RESTART])
    ]
}
