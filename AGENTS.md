# arch-dotfiles

Every machine and user setting is reproducible from this repo through `dot` (`scripts/dot.nu`, linked to
`~/.local/bin/dot`, ahead of graphviz's `dot`): a thin entry that hands plan, apply, status and set to
`scripts/lib/pipeline-cli.nu` and every other command to the whole CLI, `scripts/lib/dot-cli.nu`.

## Skills

| skill                         | for                                                                                        |
| ----------------------------- | ------------------------------------------------------------------------------------------ |
| `l-dotfiles`                  | the rule that every machine change goes through `dot`, making one, working in the checkout |
| `l-dotfiles-install`          | installing a machine (owner, generic, WSL), the boot chain, `dot sync`, another login      |
| `l-dotfiles-add-module`       | a new `configs/<group>/<module>/mod.nu`, verbs, options, running one module                |
| `l-dotfiles-add-package`      | packages in a module's meta, the mirror, removal, supply-chain pins                        |
| `l-dotfiles-apparmor-profile` | profiles, `local/` rules, denials, enforce policy                                          |
| `l-dotfiles-theming`          | wallust templates, theme switches dark and light                                           |
| `l-dotfiles-toggles`          | `scripts/toggles/toggle-*.nu` and its quickshell wiring                                    |
| `l-dotfiles-quickshell-dev`   | bar and shell: reload, logs, IPC, screenshots                                              |
| `l-dotfiles-vm-test`          | `dot test run`, the multi-hour VM test                                                     |
| `l-dotfiles-secrets-access`   | secrets, YubiKey unlock, adding a secret                                                   |
| `l-dotfiles-platform-facts`   | `platforms/` facts vs `profiles/` capabilities vs options                                  |
| `l-dotfiles-gui-testing`      | launching an app only to check it: the headless output                                     |
| `l-dotfiles-live-debug`       | status, run logs, a hung run, journals, changed files, denials, who wrote a file           |
| `l-dotfiles-streaming`        | OBS, the bar's obs widget, Spotify and Discord inspection                                  |
| `l-dotfiles-desktop-control`  | acting on the live desktop for Luca: urls, apps, windows, media, toggles, typing           |
| `l-homelab`                   | homelab services, reaching them, their secrets, requesting lab changes                     |

Every skill, these and the owner's style, personas, workflows and `l-homelab`, lives in the module `secrets/skills`
(`configs/secrets/skills/`), linked into each installed agent's skill dir once the secrets are unlocked (they name the
owner's machine); a new one appears after `dot apply secrets/skills programming/hermes`.

## Commands

- `dot test lint` (about a minute, no root): repo rules plus every `*.test.nu`/`*.test.sh`. `dot test check`: formatters
  and linters; `dot test fmt` formats. `dot test run`: the VM test.
- `dot test bench [--only <prefix>] [--runs <n>] [--slow]` (`scripts/lib/bench.nu`, a few minutes, no root): plan,
  apply, status, set, toggles and their set path (in toggles-world), the settings search, desktop-metrics, the shell's
  offscreen start, the launcher's qalc, a theme's render into scratch XDG dirs, each over warm runs against a stated
  budget; best, median, p95 and spread, the delta to each bench's last run, results in `$XDG_STATE_HOME/dotfiles/bench`;
  exit 1 when a p95 misses its budget. Run it before and after a change that claims speed; `--slow` times
  `dot test lint`. Its applies are real, into this home: it refuses any checkout but the one `~/.local/bin/dot` links,
  so never from a worktree.
- `dot apply [mod...] [--user|--system] [--packages [--yes]] [--force] [--no-system]`,
  `dot plan [mod...] [--system] [--force] [--order|--modules [--json]]`, `dot status [--brief|--json]`,
  `dot set [mod[.key] [value]] [--default] [--machine] [--json] [--no-system]`,
  `dot set platform[.key] [value] [--default]` (the platform file's keys, `platform.facts.<fact>` too),
  `dot module adopt|reset|unlink|remove|restore`, `dot explain <path|package>`, `dot log [--trace]`,
  `dot theme [theme|wallpaper|random]`, `dot secrets audit`; `dot secrets unlock|lock` are Luca's (YubiKey), never an
  agent's.
- `dot internal <cmd>` (`scripts/lib/internal.nu`): plumbing for scripts and units; `gen` regenerates
  `mirror/packages.txt`, FEATURES.md's module and options tables and `platforms/homelab.nu` (`dot sync` runs it before
  committing, lint fails when one is stale), `iso` builds the install iso.
- Agents never reach root: run dot with `DOT_SYSTEM=skip` (or `--no-system`); a system part is then pending (exit 3).
  `dot set --no-system` still stores a root-owned file through root: `DOT_SYSTEM=skip` alone keeps it out. sudo and
  pkexec take a YubiKey touch or fingerprint on Luca's side, the password as fallback.
- `dot sync` (pull, migrate, install, apply, back up, `internal gen`, signed `Generation: <n>` commit, push) is Luca's
  only commit path: agents never commit, push or run it, `--no-push` included. It enters root once, and not at all when
  nothing is due for the system layer; `dot sync --system` forces it.
- `collect-diagnostics [--root <mnt>] [dest]`: bash only, runs from a USB stick too; hardware, boot, journals, network,
  dot state. `--root` also reads an installed system mounted at `<mnt>`. `dest` defaults to a mounted `LSCK0` stick
  partition, else `$XDG_STATE_HOME/diagnostics`.

## Layout

- `configs/<group>/<module>/mod.nu`: one tool or task. Read the group's `AGENTS.md` before editing there (one
  instruction file per directory, no `CLAUDE.md`; `programming/claude` writes the global `~/.claude/CLAUDE.md` from its
  `config/CLAUDE.md`, importing `MACHINE.md` where `programming/agent-rules` writes it, the source of the machine rules
  for every agent harness). `dependencies.txt` names the groups a group reaches into and waits on; one marked
  `unordered` is reached only, its modules ordered by the reaching modules' `meta.deps`.
- A module dir's top holds only `mod.nu`, `AGENTS.md`, `README.md`, `dependencies.txt`, `.gitignore`, `*.test.nu` (and a
  `.herdr-create`/`.tms-create` those tools read in place), plus `config/` (what dot installs, or what the README says
  to paste by hand), `services/` (every systemd unit and drop-in, user or system), `scripts/` (what runs: linked
  commands, helpers, shared code) and `test/` (fixtures); a dir of sibling modules (`base/boot`) the same. `lint-layout`
  in `scripts/lib/gate.nu` enforces it and flags a unit under `config/`.
- `platforms/<name>.nuon` (facts, groups) and an optional `<name>.options.nuon` (`vm` has none): `luca-pc`,
  `luca-notebook`, `server`, `vm`, `wsl`; `dot set` and the settings window edit both, keeping each file's comments; the
  machine's choice is `/etc/dotfiles/platform`, server or custom answers `/etc/dotfiles/platform{,.options}.nuon`.
  `profiles/<name>.nuon`: user identity and capabilities (`luca`; `custom` has no file and none), its `scope: user`
  values in `<name>.options.nuon`, which `dot set` edits (custom's: `~/.config/dotfiles/options.nuon`).
- `platforms/homelab.nu`: the lab's values (`HOMELAB`), rendered from the homelab's `src/generated/lab.json` by
  `dot internal gen` and committed, so root and a fresh install read them without a checkout; never edited by hand.
- Install: `bootstrap.sh`, `dot internal bootstrap`, then `dot internal stage` runs `dot apply --packages` and
  `dot apply` across boots (`l-dotfiles-install`).
- `migrations/<NNNN>-<slug>.nu`: one-time `up` changes; fresh installs mark existing ones as run. One every machine ran
  is deleted, `0000-sample.nu` stays, and the next number goes on from 0031.
- `scripts/` (commands in `~/.local/bin`), `scripts/lib/` (the engine: `module.nu` API, `pipeline-cli.nu` the process
  `dot plan|apply|status|set` run in, `pipeline.nu` one layer's run, `converge.nu` plan/apply, `system-apply.nu` root
  entry), `scripts/toggles/`. `scripts/identity/envrc`: per-repo credential isolation, installed into a repo's
  git-ignored `.identity/` by `identity-init`.
- `configs/secrets/`: private submodule, pulled only with the profile's `secrets` capability. `keys/` is git-crypt
  (credentials), `state/` plaintext app state, plus the owner's own modules (applied last, packages kept off the
  mirror). Anything else there makes sync refuse.
- `themes/` (palettes), `wallpapers/` (credited art; bought ones in `~/sync/wallpapers`, a user's own in
  `~/pictures/wallpapers`), `showcase/` (README screenshots).
- `mirror/`: own pkgbuilds, `overrides.conf`, `iso/` (the install iso; only its stub `lsck0-install` is frozen on a
  stick).

## Conventions

- Everything reproducible through `dot`; nothing set by hand.
- Every test, `dot test run` included, runs as the agent's own user: no sudo, no password, no YubiKey
  (`l-style-testing`).
- User layer (`link`) never uses sudo and may read user facts; system layer (`system`) runs as root from the root copy
  `/var/lib/dotfiles/repo` and never reads user facts. Lint enforces both.
- Machine facts in the platform (`platform-has`), the one user capability in the profile (`profile-has secrets`),
  settings in typed options. Never gate on a username.
- Modules declare what they want (`scripts/lib/module.nu`); the engine applies the difference. Managed files are copies
  with their hash recorded; a changed copy is kept until `dot module adopt` or `reset`; files dot never wrote are taken
  over; both preserved aside. Links only where an app reads the repo live. dot writes nothing into `~/sync` but
  `~/sync/.stignore`, where `core/syncthing` keeps its `**/.identity` and `/vendor` lines (the capture and notes tools
  write their notes there at runtime).
- Keep `$HOME` clean: env var to `configs/base/xdg/config/app-dirs.conf`, hardcoded dirs to `RECLAIM` in
  `configs/base/xdg/scripts/reclaim.nu` (a row names its tool's file in `program`, and its link waits for that file),
  forced non-dot dirs to `home.hidden`.
- A module's sources are module-relative (`unit-file services/foo.service`, `dropin x.service services/foo.conf`,
  `link-commands scripts/foo.nu`); a new file goes under `config/`, `services/` (every systemd unit and drop-in),
  `scripts/` or `test/`, never loose at the module's top.
- Native over bolt-on: the tool's own mechanism (Hyprland rules, systemd units, pipewire config, pacman hooks, udev),
  never a wrapper or polling script.
- A nushell script that runs as root on arguments its caller chose takes neither `def --wrapped main` nor a value-taking
  flag: nu evaluates `--flag=(expr)` in argv before main runs. Pass-through helpers are sh or bash. A rest positional or
  `--` lets it in too: an unprompted nu pkexec target's polkit rule matches all of `command_line`.
- MCP servers: `mcp-servers` in the owning module registers them with Claude Code, Gemini, Copilot and Hermes; only when
  the tool is installed, pinned when third-party, local (stdio or loopback).
- One extension pattern: a new capability is a new file following the convention (module, option, package, migration,
  toggle, theme, profile); adding the file is the whole change.
- `dot` manages this machine only.

## Backups

One home per kind of data, no catch-all: config in git; app state in `configs/secrets/keys/<app>/` (logins, tokens) or
`state/<app>/`, restored by the module; shared live data in `~/sync`; work in its own git remotes.

## Gotchas

- `FAILURES.*` at the root: what failed in the last run; `config.log`, `install.log` and `sync.log` beside them hold the
  terminal output. `dot log [run] [--trace]` merges root's run files (`/var/lib/dotfiles/runs`); a crash leaves
  `<state>/crash.json`, which `dot status` notes (`crash`) until that command goes through again. `dot status` also
  notes a LUKS root without a TPM2 or FIDO2 token (`luks`).
- State: `$XDG_STATE_HOME/dotfiles` (root: `/var/lib/dotfiles`); `modules/<id>/<verb>.nuon` is the one record of what
  dot wrote; `ledger` holds units, packages, migrations.
- Locked secrets start with `\0GITCRYPT` (`secret-is-plaintext`); never write into `configs/secrets/` while locked.
- Hyprland config and dispatch are Lua; `GDK_SCALE` scales only GTK under xwayland, every other toolkit its own way:
  `configs/desktop/hyprland/AGENTS.md`.
- `~/.config/<app>` holds managed copies: a repo edit changes nothing until `dot apply <group>/<module>`.
  `file-text --generated` outputs are overwritten without a drift check whenever their module runs; `dot explain <path>`
  names the writer.
- GUI testing stays on the agent's own headless output (`l-dotfiles-gui-testing`).
- nu's own `mkdir` and `cp` read the umask by setting it to 0 and back, so two job threads racing there leave the
  process and all it starts at umask 0. The engine (`scripts/lib`) uses `dir-create` and `^cp`; `lint-umask-race`
  enforces it, `dot status` fails on world-writable files where code runs (`writable`).
- A module runs only when its group is in the platform's `groups` and its `enable` option is true.
