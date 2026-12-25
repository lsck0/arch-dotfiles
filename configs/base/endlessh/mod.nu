use std/assert
use module.nu *

export const meta = {packages: {native: [endlessh-git]}, volatile: true, deps: [base/ssh], native_only: [system]}

export def system [cfg: record] {
    let ssh = $cfg.deps."base/ssh"
    assert ($ssh.port in 1..65535) $"endlessh: base/ssh listens on ($ssh.port)"
    # the switch below yields 22 to sshd, so 22 is the one port the tarpit may hold
    assert ("Port 22" in (file-lines config/config)) "endlessh: config binds another port than the one sshd gives up"

    [
        (file-copy config/config /etc/endlessh/config)
        (dropin endlessh.service services/override.conf)
        # the declared port, not sshd -T: base/ssh writes the new one only after every module has planned
        (unit-switch endlessh.service ($ssh.server and $ssh.port != 22) --now)
    ]
}
