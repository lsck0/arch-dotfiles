use std/assert
use module.nu *

export const meta = {
    doc: "Desktop notifications for failed units, dot runs, install banners, updates and audits"
    packages: {pacman: [arch-audit lynis]}
}

export def system [cfg: record] {
    if not (command-exists lynis) { return [] }

    # root runs the installed copy, never a file of the checkout its owner can write
    let audit = open --raw services/lynis-audit.service
    assert ($audit | str contains "ExecStart=/usr/local/bin/lynis-audit") "failure-notify: the audit unit does not run the installed copy"
    assert ("lynis" in $meta.packages.pacman) "failure-notify: nothing installs lynis"

    [
        (file-copy scripts/lynis-audit.nu /usr/local/bin/lynis-audit --mode 755)
        (unit-timer lynis-audit.timer "Monthly lynis security audit" --service --calendar monthly --delay 1h
            --ac-power --enable --now)
    ]
}

export def link [cfg: record] {
    if not (command-exists notify-send) { return [] }

    assert ($env.DOTFILES | str starts-with "/") $"failure-notify: DOTFILES is ($env.DOTFILES), systemd takes no relative path"
    let handler = open --raw services/failure-notify.conf
    assert ($handler | str contains "OnFailure=failure-notify@") "failure-notify: the drop-in calls another handler than the one exempted below"

    [
        # the handler must not be its own OnFailure=
        (dropin service services/failure-notify.conf --name 10-failure-notify.conf)
        (file-link /dev/null (unit-dir | path join failure-notify@.service.d 10-failure-notify.conf))
        (link-commands scripts/system-notify.nu scripts/update-check.nu scripts/doctor-check.nu)
        (unit-file services/failure-notify@.service)
        (unit-file services/system-notify.service)
        (unit-timer update-check.timer "Daily check for package updates and security advisories" --service
            --calendar daily --delay 1h)
        (unit-timer doctor-check.timer "Hourly check of this machine against its declared state" --service
            --boot 5min --every 1h --delay 5min)
        (unit-timer recovery-drill.timer "Monthly look whether the paper-key recovery drill is due" --service
            --calendar monthly --delay 1h)
        # not --now: the notice belongs to the next login, not the middle of a run
        (unit-file services/failures-login.service --values {DOTFILES: $env.DOTFILES} --enable)
        # ly holds tty1, where agetty would show the install chain's /etc/issue.d banners
        (unit-file services/banners-login.service --enable)
        (unit-enable system-notify.service --now)
        (unit-switch update-check.timer (command-exists checkupdates))
        (unit-enable doctor-check.timer)
        (unit-switch recovery-drill.timer (profile-has secrets))
    ]
}
