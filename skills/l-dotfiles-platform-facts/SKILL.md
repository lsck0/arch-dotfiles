---
name: l-dotfiles-platform-facts
description: "Choosing between a module option, a machine fact (platforms/*.nuon, platform-has) and a user capability (profiles/*.nuon, profile-has), the platform file keys and editing them (dot set platform.<key>, the settings window), and adding a fact or capability. Load when a module must behave differently per machine or per user. Writing the module itself: l-dotfiles-add-module."
---

# platform-facts

## Which one

A module that behaves differently per machine or person reads one of three things.

1. A setting is a typed option in `mod.nu`. Prefer this. It is valued in `platforms/<name>.options.nuon` with
   `dot set --machine`, or in `~/.config/dotfiles/options.nuon` with `dot set`, which works only for `scope: user`
   options. The default scope is machine. A server or custom machine keeps its values in root's
   `/etc/dotfiles/platform.options.nuon`, which `dot set` refuses.
2. A property of the machine is a fact, read with `platform-has <fact>` or `$env.FORM_FACTOR`. Facts cover form factor,
   homelab, wireguard, own secure boot keys, `lsck0_snapshot` and the `offload` role `target` or `client`. A fact is the
   only gate a `system` verb may use.
3. A property of the person is `profile-has secrets`, user layer only. Personal rollouts gate on `owner-unlocked`, see
   `l-dotfiles-secrets-access`.

Rules.

- Never a username or hostname check.
- `platform-has homelab` says the machine is on the lab, not who logs in. A `--profile custom` login on luca-pc has it
  too. Personal content like accounts, employer domains and bookmarks goes behind the profile or into
  `configs/secrets/`.
- A homelab value like a domain, address, subnet or mirror is never a literal. `use platforms/homelab.nu [HOMELAB]` as
  the default of an option a platform may override, acted on only behind `platform-has homelab`.

## Platform file

The platform file says what this machine is and which groups run on it.

`platform-load` in `scripts/lib/platform.nu` takes the first of `/etc/dotfiles/platform.nuon` for server or custom,
`platforms/local.nuon`, and `platforms/<name>.nuon` for the name in `/etc/dotfiles/platform`. A name whose file is
missing is an error, never a fallback. With no name and no local file the platform is empty and every group runs.

The keys are `PLATFORM_KEYS`, typed like module options. They are `hostname`, `label`, `form_factor`, `groups`,
`extra_packages`, `facts`, `packages_keep`, `flatpak_keep` and `nix_keep`. `form_factor` is desktop, laptop, server, vm
or wsl, probed when unset. `groups` lists groups or `group/module`, never `secrets`. Unset means all, and it is never
empty. `extra_packages` also land in `mirror/packages.txt`.

`platform-errors` is the one check. The load, `dot test lint` and every write run it. Unknown keys or facts, a wrong
type or choice, a missing group and empty `groups` fail. `platforms/server.nuon` is the server template.

Edit it with `dot set platform.<key> <value>` or `platform.facts.<fact>`, or in the settings window's MACHINE section.
`--default` unsets, `dot set platform` lists. Only that key's lines change. `hostname` names the platform and stays
fixed. Root's `/etc/dotfiles/platform.nuon` is refused like its options file. `label` is stored only. `form_factor`,
`groups` and facts wait for the next `dot apply`, so they are pending with exit 3, and the window runs it. The package
lists wait for `dot apply --packages`.

## Add a fact

A new fact is a spec plus the platforms that set it.

1. Add its spec to `PLATFORM_FACTS` in `scripts/lib/platform.nu` with `type`, `default`, `label`, `doc`, plus `choices`
   or `pattern` for a constrained value.
2. Set it in `facts` of the platforms that need it. Unset is off.
3. Read it with `platform-has`. A module acting on a fact also undoes its work when the fact is unset.
4. Run `dot test lint`.

## Add a capability

A capability goes into `PROFILE_CAPABILITIES` in `scripts/lib/profile.nu` plus `profiles/<name>.nuon`. The live copy is
`~/.config/dotfiles/profile.nuon`, chosen at install or by `adduser-dotfiles`, never by login name.
