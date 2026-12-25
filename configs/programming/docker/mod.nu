use std/assert
use module.nu *

export const meta = {packages: {pacman: [ctop docker docker-buildx docker-compose lazydocker trivy]}}

export const options = {
    prune_age_days: {type: int, default: 7, doc: "Age past which dangling images and build cache are pruned", label: "Prune age (days)", min: 1}
}

const HOURS_PER_DAY = 24

export def link [cfg: record] {
    [
        (shell-aliases docker)
        (file-copy config/lazydocker.yml (xdg config lazydocker config.yml))
    ]
}

export def system [cfg: record] {
    let days = $cfg.prune_age_days
    let age = {AGE_DAYS: $days, AGE_HOURS: ($days * $HOURS_PER_DAY)}
    let daemon = open config/daemon.json
    assert ($days > 0) $"docker: a prune age of ($days) days drops the cache of the build just done"
    assert ("hosts" not-in $daemon) "docker: hosts in daemon.json clashes with docker.socket's -H, the daemon does not start"
    assert ($daemon.ip-forward-no-drop? == true) "docker: its own FORWARD drop would cut the libvirt and lxc bridges"
    assert ($daemon.no-new-privileges? == true) "docker: a container's setuid binaries would gain root"

    [
        # forwarding policy lives in inet fw: docker's own FORWARD drop would also cut libvirt and lxc bridges
        (file-copy config/daemon.json /etc/docker/daemon.json --then (unit-restart docker.service --if-running))
        (unit-enable docker.socket)
        # at each daemon start, and weekly for one that stays up (a server's runs for months)
        (unit-file services/docker-prune.service --values $age --enable)
        (unit-timer docker-prune.timer "Prune docker images and build cache weekly" --calendar weekly --delay 1h --enable --now)
    ]
}

# no docker MCP: its host mount is root-equivalent for anything that reaches it
