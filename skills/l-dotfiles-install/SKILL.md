---
name: l-dotfiles-install
description: "Installing a machine from this repo (lsck0 iso, Arch ISO one-liner, WSL), the unattended boot chain and resuming a stopped one, its /etc/issue.d banners, what dot sync does, and adduser-dotfiles. Load when setting up or reinstalling a machine or login, when a chain stopped, or to predict a sync. Testing in a VM: l-dotfiles-vm-test."
---

# install

An install runs in three stages, unattended. `bootstrap.sh` sets up nushell and a verified checkout, then runs
`dot internal bootstrap`. That does keyboard, disk, base system, user and root copy, and arms the chain. Then
`dot internal stage` runs `dot apply --packages` and `dot apply` on their own boots. At the end it retires itself and
its sudo drop-in, or stops disarmed.

## Install

A machine installs from the lsck0 iso, the official Arch ISO or WSL.

- The lsck0 iso is `https://mirror.lsck0.dev/iso/archlinux-lsck0-latest-x86_64.iso`, written raw to a stick. Check it
  against `.sha256` and `.sig`. The key is `configs/base/pacman/config/archrepo.asc`, the signer
  `HOMELAB.mirror.isoSigner` in `platforms/homelab.nu`, `88042EFBF5F141C2ACF4697ADD84D7C4053DD354`. Build one with
  `dot internal iso`, which needs root and mkarchiso. Its stub autologins, waits for internet, clones master, checks
  HEAD's signature and runs `bootstrap.sh`, which starts `dot internal iso-install`.
- From the official Arch ISO it is `curl -fsSL https://install-linux.lsck0.dev | sh`.
- WSL takes the same line in a fresh Arch distro's root shell. It has no disk, bootloader or chain.

`bootstrap.sh` is bash and runs only on the Arch ISO or WSL. It refuses unless HEAD is signed by
`SIGNING_KEY_FINGERPRINT`, and `BOOTSTRAP_INSECURE=1` skips that. Nothing is written before the summary's `install`.
Login name, profile and machine are independent. Nothing derives from the login name.

Read [reference.md](reference.md) for answer files, the questions, unattended `BOOTSTRAP_*` variables, WSL details and
the sync's due logic.

## Check the chain

A stopped or odd install shows its state in these places, in this order.

1. `/var/lib/dotfiles-stage/log` has one `<stage>: ok` per stage.
2. `install.log`, `config.log`, `FAILURES.install` and `FAILURES.config` in the checkout, and
   `/var/log/lsck0-install.log`.
3. The install stage goes on by `/var/lib/dotfiles/install-pass`, not by dot's exit code, see `stage-next` in
   `scripts/lib/stage.nu`. With the pass written it goes on to config, even after a partial pass. Modules missing
   packages stay pending, exit 3. With no pass a reboot retries after a backoff, 3 attempts in all, each counted before
   it runs.
4. After a third attempt without a pass, the chain stops before config and disarms. The stage LUKS key slot, keyfile and
   initramfs drop-in go, then `next`, the unit and the passwordless sudoers drop-in. A `stopped` marker stays. The disk
   asks for its passphrase again, sudo for the password, nothing retries.
5. The banner `/etc/issue.d/dotfiles-stage.issue` names what failed, how to get online on a fail-closed network, and the
   resume. Getting online is
   `dot set --machine base/networkmanager.untrusted_policy firewall-only && dot apply --system`. On a custom or server
   platform `dot set` refuses its options, so it is a `sudoedit` of root's options file.
6. To resume, Luca runs `dot internal stage` at a terminal. It refuses without a tty. sudo asks once, the chain is
   re-armed and the install runs. The disk key is not re-added, so each later boot asks for the passphrase.
7. A failed config stage also ends the chain disarmed, with `/etc/issue.d/dotfiles-config.issue`. The first full
   `dot apply` of both layers without failure removes it, see `config-banner-clear` in `scripts/lib/run.nu`. A secrets
   profile whose YubiKey was missing gets `dotfiles-secrets.issue`. `base/yubikey` drops it once unlocked.
8. A config stage that ends with modules waiting on the network gets `dotfiles-pending.issue`. Waiting means offline, or
   a remote down, and what waits behind them. The banner says which, why and the one command once online. The first run
   after which no module waits on the network removes it, see `pending-banner-clear` in `scripts/lib/run.nu`.
9. Strict DNS-over-TLS on a network that drops tcp 853 reads `DNS-over-TLS unreachable (port 853 blocked?)` in that
   banner, in `dot status` and in the pending lines. The way through is the captive portal window,
   `pkexec /usr/local/bin/toggle-root portal on && dot apply`.
10. With portmaster up in the desktop group and no name resolving, the reason reads `portmaster resolves no names`. The
    way through is `sudo systemctl stop portmaster.service && dot apply`, until the next boot.
11. A display manager hides these banners. `base/failure-notify`'s `banners-login.service` shows them as a notification
    at the graphical login.

## Updating

Each login updates with `dot sync`, which is Luca's. Agents never run it. One run pulls `origin/master`, migrates,
installs, applies, runs every module's `update` verb, and logs to `sync.log`. The submodule is pulled only with
`secrets`. Root is entered once, and not at all when nothing is due, see `system-due` in `scripts/lib/run.nu`.
`--system` forces it.

Only the machine holding the `SIGNING_KEY_FINGERPRINT` secret key backs up, runs `dot internal gen`, commits and pushes.
An unsigned origin head merges nothing. Local edits are autostashed. A conflict stops the run. A checkout off `master`
refuses.

## Another login

`adduser-dotfiles <name> [--profile luca|custom]` adds a login. It is a root-owned sh wrapper run with sudo. It creates
the user, never wheel, with its checkout, profile and user layer. Without `--profile` it asks on a tty, else it picks
`custom`. It is rerun-safe, and an existing `profile.nuon` is kept. A `secrets` profile adds the login to
`/var/lib/dotfiles/owners`. From there `configs/secrets/yubikey` maps their YubiKey in `/etc/u2f_mappings` on the next
system run.
