# install reference

## lsck0 iso stub

The stub on the stick gets online, fetches master and hands over to it.

- It waits for internet, meaning archlinux.org and github answering. It uses cable, else the answer file's `wifi` or a
  picker, and never goes on offline. Then it clones master, checks HEAD against the iso's signing key and runs that
  `bootstrap.sh` with `LSCK0_INSTALL=1`.
- Frozen on the stick are the stub up to its newer-stub switch, which covers network, clone and signature check, and the
  trust anchor from `bootstrap.sh`. Everything else comes from master at install time. Only a change to the frozen part
  needs a reburn. A newer verified stub on master replaces the stick's.
- The lab mirror is probed apart, at the `[lsck0]` Server of the iso's own `pacman.conf`. An iso without one skips it.
  On an outage the bootstrap drops `[lsck0]` from the live `pacman.conf` through `pacman-conf-lsck0` and installs
  without it. A platform with the `homelab` fact stops before the disk is touched, and that is re-checked at pacstrap.
- pacstrap downloads with the installed system's `ParallelDownloads`, through `pacman-conf-parallel`, not the iso's.
- `efibootmgr --bootnext` points at the new ESP before the reboot. Each stage reboot sets BootNext to its own entry.

## Answer files

An answer file answers the questions ahead of time.

- It is `lsck0.nuon` or `lsck0.<name>.nuon` on a FAT32 partition labelled `LSCK0`, and in other places. The keys are in
  `mirror/iso/lsck0.example.nuon`. `lsck0.*` boot parameters map to `BOOTSTRAP_*`. An answered key is not asked.
- With one file found there is a 10 s yes/no, then it is used. With several there is a menu plus "no answer file". It
  takes the first after 10 s only when that is the one file saying `unattended: true`. A file that does not parse is
  listed as ignored. Only the pick's `source` files are staged, and a missing one stops the install. The second stage
  does not search again.
- `unattended: true` skips the summary and asks each `"ask"` password once up front under the install's keymap. It logs
  to `/tmp/lsck0-install.log`, copied to `/var/log/lsck0-install.log`.
- Unattended, a disk whose ESP holds `/boot/dotfiles-stage-in-progress` is refused unless `reinstall: true`. The same
  comes from `BOOTSTRAP_REINSTALL=1` or the one-boot `lsck0.reinstall=1`. A running chain is left to finish, a stopped
  one is named with its resume.
- The answer file's `source` is an unverified tree over master, the vm test's. It is used only with `lsck0.insecure=1`
  on the kernel command line (the vm test passes it as an SMBIOS `io.systemd.boot.kernel-cmdline-extra`) or after a yes
  on the console; being in a VM alone is not enough.

## Questions

The questions live in `scripts/lib/bootstrap/questions.nuon`, in ask order. Each entry has an id, which is the
answer-file key, plus kind, title, text, options, default, `BOOTSTRAP_*` env and `when`. Code steps are entries with
`step`. Top-level `answers` holds answer-file-only keys, `messages` and `summary` every other text. Wording, order or a
new question is an edit there. `bootstrap.nu` only walks the list. Prompts stay short, one question, the options, at
most one line of context for a risky choice.

- Order. Keyboard, profile, machine, home network, disk, encryption, login name, passwords, summary. `server` and
  `custom` add theirs after home network. Encryption is LUKS2, default yes.
- Profile. `profiles/<name>.nuon` for luca, or `custom`, the default with no capabilities. It is copied to
  `~/.config/dotfiles/profile.nuon`.
- Machine. `server` comes first, not on WSL, then `custom`, then each `platforms/<name>.nuon` by `label`. WSL offers
  only `wsl`, and `vm` is hidden. A named pick goes to `/etc/dotfiles/platform`.
- `server` and `custom` ask hostname and an ssh key, where empty means console only. Off WSL they also ask timezone,
  locale and secure boot, which is `own`, `microsoft` or `off`. `microsoft` is the default, and `off` is the default
  when the firmware is not in Setup Mode. The `firmware` step reads that first. They write `/etc/dotfiles/platform.nuon`
  and `.options.nuon`. `server` is base plus docker. `custom` asks the groups.
- Esc or Cancel in a question offers back, again or quit. Back goes to the previous question with every answer
  prefilled. A refused answer stays in its box under the question's `invalid` text.
- Off WSL the bootstrap refuses below 2 GiB RAM before any question. That is MemTotal less 10% reserve. argon2id takes a
  quarter of MemAvailable, at most cryptsetup's 1 GiB.

## Unattended variables

With no tty or with `BOOTSTRAP_ASSUME_YES=1`, answers come from env. Each question's `env` and `default` in
`questions.nuon` is the reference.

- `BOOTSTRAP_{USERNAME,DISK,PASSWORD,USER_PASSWORD,ROOT_PASSWORD,KEYMAP}`. The keymap defaults to de-latin1, and
  `BOOTSTRAP_KEYMAP_DEFAULT` only preselects. There is no username default.
- `BOOTSTRAP_PROFILE` defaults to custom.
- `BOOTSTRAP_PLATFORM=<name>|server|custom` defaults to custom. The `bootstrap.sh` argument wins.
- `BOOTSTRAP_HOME_NETWORK=0|1`
- `BOOTSTRAP_ENCRYPT=0|1` defaults to 1.
- Server or custom also take `BOOTSTRAP_{HOSTNAME,GROUPS,TIMEZONE,LOCALE,SSH_KEY,SECURE_BOOT}`.
- `BOOTSTRAP_SERVER=1` turns custom into server.

## WSL

WSL gets keyring, upgrade, a wheel user and `wsl.conf`. That sets systemd, default user, hostname and no Windows PATH.
It also gets a verified repo, `~/.local/bin/dot` and a minimal `~/.zshenv`/`~/.zshrc`, and the first apply takes both
over. Machine `wsl` has groups base, core and programming, no homelab. Firewall, vpn and tor modules are off. Hardware
modules skip themselves, so sudo is password only. There is no YubiKey without USB passthrough, so unlock with
`dot secrets unlock --identity <age file>`.

Luca tests it on Windows. He runs `wsl --install archlinux`, then the `bootstrap.sh` one-liner from
`raw.githubusercontent.com/lsck0/arch-dotfiles/master/bootstrap.sh` piped to bash, then `wsl --terminate archlinux`.
Then he checks `systemctl is-system-running` for running or degraded, `dot sync --no-push` and `dot status --brief`.

## When a sync enters root

A sync enters root only when something is due, see `system-due` in `scripts/lib/run.nu`. Due is a failed or pending
check, work in the system plan, undeclared packages, pending migrations, changed system secrets, or an edit to
`/etc/dotfiles/platform*` since the last clean entry, `platform-edited`. Else a package upgrade makes it due.

Some things are not due. A root copy that differs only in files root never acts on is not, see `root-acts-on` in
`scripts/lib/system.nu`. Packages and modules waiting only on the mirror's next build are not, until checkupdates lists
an awaited package, `awaited-arrived`. A module with `meta.secrets` undoing outputs is not.

The user side skips a module whose input and root record match `~/.local/state/dotfiles/system-inputs.nuon`, saved after
a clean root entry. A non-wheel login converges its user layer only.
