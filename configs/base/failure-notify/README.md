# failure-notify

It sends desktop notifications for things that would otherwise sit in the journal.

- A failed user service, through `OnFailure=failure-notify@%N.service`. kwalletd6 is left out because it exits nonzero
  by design, and KWallet is disabled here anyway. An unnamed `systemd-run` job, `run-u*` or `run-p*`, an offload job,
  `offload-*`, and a sandbox build job, `sandbox-build-*`, are left out because their caller has the exit status. So is
  a failure while the graphical session or the user manager stops, like a logout or a switch from Plasma to Hyprland,
  since the apps die with their compositor. A unit that fails again replaces its own card, so one outage of a timer is
  one card.
- `FAILURES.*` from the last dot run, at login through `failures-login.service`.
- The install chain's `/etc/issue.d/dotfiles-*.issue` banners, at login through `banners-login.service`. They cover
  modules waiting on the network, a failed config stage and locked secrets. A display manager holds tty1, where agetty
  would show them.
- `system-notify` shows failed system units, smartd warnings and `dotfiles-health` reports, at most hourly per unit or
  report.
- `update-check` runs daily and shows pending updates and fixable security advisories.
- `lynis-audit` runs monthly as root, where lynis is installed. It logs the hardening index and the first warnings as a
  `dotfiles-health` report that `system-notify` shows.
- `doctor-check` runs `dot status --json` hourly, leaves pending work out and notifies once per new set of findings.
- `recovery-drill` runs monthly with secrets and reminds you when the paper-key drill is over a year old.
  `dot secrets audit drilled` records the drill.
