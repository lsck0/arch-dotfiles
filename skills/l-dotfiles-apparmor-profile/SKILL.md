---
name: l-dotfiles-apparmor-profile
description: "Writing or adjusting AppArmor profiles and local/ drop-ins in configs/base/apparmor, reading DENIED lines, apparmor.test.nu, the aa command and the enforce policy. Load when an app is blocked by AppArmor, a profile transition is not found, or a new app needs confinement. Reproducing the denial in a GUI app: l-dotfiles-gui-testing."
---

# apparmor-profile

Profiles confine programs, and they are built on apparmor.d through `aa-install`. The pieces live in
`configs/base/apparmor/`.

- `config/profiles.conf` holds the mode of every deployed profile, `<name> <mode>[,flags]`. `,flags` is only for
  apparmor.d's. An own profile keeps its flags in its `profile` line and `mod.nu` writes the mode into it.
- `config/profiles/<name>` holds own profiles, installed as `/etc/apparmor.d/<name>.dotfiles`. The first line is
  `# managed by arch-dotfiles/apparmor`, then `abi <abi/4.0>,` and `profile <name> <attachment> flags=(...)`.
- `OVERRIDES` in `mod.nu` lists apparmor.d profiles with a brace attachment, like firefox, thunderbird, libreoffice and
  browserpass. They are regenerated as own profiles from the installed one, only the attachment swapped. Apply and test
  fail once apparmor.d stops shipping one. A `profile transition not found` denial into an apparmor.d program is this
  case.
- `config/local/<name>` holds extra rules for an apparmor.d profile, installed as `/etc/apparmor.d/local/<name>`. The
  name must be in `config/profiles.conf`.
- `config/abstractions/<name>` is installed as `abstractions/dotfiles/<name>`.

## Rules

- Everything that opens other people's content stays `enforce`. That is browsers, mail, chat, media, documents, images,
  archives and `child-open*`. `apparmor.test.nu` fails otherwise.
- Backing a profile off is Luca's, on one machine, never in the baseline. He runs `aa complain|off|enforce <profile>`
  with sudo. It writes `/etc/apparmor/{flags,include}.d/manual.conf` and survives runs. `aa` with sudo shows loaded
  modes and his choices. `aa list [filter]` lists apparmor.d's names without root.
- A rule names the checkout `@{DOTFILES}`, never `projects/arch-dotfiles`, or the test fails.
- A confined program may only exec into a loaded profile.

## Fix a denial

A denial gets the narrowest rule that stops it, then a reload.

1. Reproduce it. A GUI app goes the way `l-dotfiles-gui-testing` allows, so ask Luca first. Then read
   `journalctl -k -b --no-pager -g 'apparmor="DENIED"' | tail` for `profile=`, `operation=`, `name=` and
   `requested_mask=`.
2. Add the narrowest rule to `config/local/<profile>` or `config/profiles/<profile>`. Prefer an abstraction, like
   `include <abstractions/dotfiles/viewer-read>`.
3. Run `configs/base/apparmor/apparmor.test.nu` until it exits 0. It needs no root.
4. Run `DOT_SYSTEM=skip dot apply`, which leaves the system part pending with exit 3. Then ask Luca for
   `dot apply --system`. It installs, reloads and fails when a profile is not in its mode. It does nothing on WSL and
   installs no profiles without apparmor.d.
5. Retry and recheck the log. Go back to 2 while denials remain.

Luca has a quicker loop with sudo, followed by `dot apply --system` all the same.

```bash
sudo install -m644 configs/base/apparmor/config/local/<p> /etc/apparmor.d/local/<p>
sudo apparmor_parser -r /etc/apparmor.d/<file>
```

`<file>` is `<p>.dotfiles` when it exists, for an own profile or an `OVERRIDES` entry. Else it is `<p>.apparmor.d` when
that exists, else `<p>`. Never reload the bare `<p>` of an own profile. It is the stock unconfined stub and replaces the
enforced one.
