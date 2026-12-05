---
name: l-dotfiles-secrets-access
description: The git-crypt configs/secrets/ submodule (keys/, state/, owner modules), YubiKey unlock, the owner-unlocked gate, how link and system verbs read a secret, and adding one. Load before touching anything under configs/secrets/ or writing a module that needs a credential or personal config. Homelab sops secrets are l-homelab-secrets.
---

# secrets-access

Never print, copy out or commit a secret's value. Name locations only. `dot secrets unlock|lock` are Luca's, they take a
YubiKey touch, and never an agent's. Never write into `configs/secrets/` while it is locked.

## Check before touching

Check whether `keys/` is unlocked before you read or write there.

```bash
nu -c 'use scripts/lib/secrets.nu *; secret-is-plaintext configs/secrets/keys/pgp/private.asc'   # true: unlocked
```

Locked files start with `\0GITCRYPT`. If it is locked and you need it, ask Luca to run `dot secrets unlock`. Never wait
in a loop. With the `secrets` profile, `dot apply` and `dot sync` unlock by themselves at a terminal. An agent's apply
has none and leaves them locked, saying so.

## Layout

Secrets, plain state and the owner's modules each have their own place.

- `configs/secrets/` is the private submodule `github.com/lsck0/secrets`, pulled only with the profile's `secrets`
  capability.
- `keys/` holds every secret. It is the only git-crypt path.
- `state/` holds plaintext app state that is no credential. It is readable locked.
- `configs/secrets/<module>/` holds the owner's own modules, plaintext. `skills` holds every agent skill but the public
  `skills/l-dotfiles*`. `dot sync` refuses any new or changed file outside `keys/`, `state/` and the module dirs.
- `configs/base/yubikey/config/` is what a fresh install reads first. That is the sealed git-crypt key
  `secrets.key.age`, plus one `age-<serial>.identity` and one passphrase-protected `ssh-<serial>` stub per YubiKey.
- `configs/secrets/yubikey/` holds `recipients.txt` with the offline recovery key, `RECOVERY.md` and `u2f_keys`.
  `u2f_keys` is mapped in `/etc/u2f_mappings` to each login in `/var/lib/dotfiles/owners`. Its `link` merges
  `keys/age.txt` and the identities into `~/.config/sops/age/keys.txt`.

## Gate personal rollouts

Anyone can install the dotfiles, so personal config rolls out only when the `secrets` profile is selected and the
YubiKey has unlocked `keys/`.

- Gate on `owner-unlocked` from `scripts/lib/secrets.nu`, not `profile-has secrets` alone. When it cannot roll out, an
  owner-only module skips with a one-line log, like `bugwarrior` and `projects`. A value gate falls back to the generic
  value, like `core/git`'s identity and `core/gnupg`'s default-key.
- The exception is a rollout that checks its secret at run time. It gates on `profile-has secrets` alone, so it works
  after an unlock without a re-apply. `configs/base/AGENTS.md` lists them.

## Read one in a module

`link` and `system` verbs read secrets in different ways.

- `link` reads `$env.DOTFILES/configs/secrets/keys/<file>`, guards with `secret-is-plaintext` and skips with a message
  when locked. See `configs/programming/projects/mod.nu`.
- `system` never reads `keys/`. List the paths in `meta.secrets`, relative to `keys/`, where `{host}` is this machine's
  hostname. `dot apply` streams them and the platform's `wireguard` to a tmpfs. Read one as `system-secret <path>`. A
  locked file is absent.
- State a `backup` verb carries back is guarded with `secret-seed-guard <dir> <witness>`. It fails on live state at
  `<witness>` the repo never seeded, meaning there is no `<dir>/.from-secrets`, which `secret-seed-mark <dir>` sets.

## Add one

A new secret is a file under `keys/`, committed by Luca.

1. Check it is unlocked, see above. Put the file under `configs/secrets/keys/`. Anywhere else in `configs/secrets/` it
   is committed in plaintext.
2. If a system module needs it, add its path to that module's `meta.secrets`.
3. Luca's `dot sync` commits and pushes, submodule first. Agents never do.

## Gotchas

- `age-plugin-yubikey` prints no prompt. The key's blink is the only cue for a touch.
- Touch steps, `with-touch` in `configs/base/yubikey/scripts/yubikey.nu`, cap each attempt at 15 min with
  `TOUCH_ATTEMPT_S` and retry until `TOUCH_WAIT`, 30 min. The pull clones about 300 MB, and a shorter cap restarts it
  forever.
- `timeout` needs `--foreground`. Otherwise ssh reading `/dev/tty` after the touch stops on SIGTTIN and hangs invisibly.
  Ctrl+C misses that process group too, which keeps holding the key, so a manual `age -d` then hangs with no blink.
- The ssh stub decrypts once into a 600 temp copy with `stub-decrypt`. Without a tty the pull is skipped. Check a stub
  with `ssh-keygen -y -P "" -f <600 copy>`, which fails while encrypted.
- With no YubiKey, a pulled worktree unlocks via the PGP key. `dot secrets unlock --identity <age file>` is the recovery
  path. pcscd on the bare ISO serves root without polkit.
