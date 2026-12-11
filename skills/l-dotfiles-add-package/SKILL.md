---
name: l-dotfiles-add-package
description: Adding or removing a package in a module's meta (pacman, native, flatpak, nix), checking the [lsck0] mirror serves it, how removal asks, and the supply-chain pins (fetch-file, fetch-git, mcp-uvx, npm ci, pins.test.nu). Load when a module needs a new program, download, PyPI or npm tool, or git source. A whole new module is l-dotfiles-add-module.
---

# add-package

## Steps

A package goes into a module's meta, then the mirror serves it and `dot` installs it.

```nu
export const meta = {packages: {pacman: [btop], native: [], flatpak: {"org.app.Id": "<commit>"}, nix: []}}
```

1. Declare it in the module that needs it, like above. `native` is hardware-only, skipped on WSL. flatpak is pinned to a
   commit, installed `--user` and masked. Bump it with `flatpak remote-info --log flathub <app>`. nix is pinned by
   `NIXPKGS` in `scripts/lib/run.nu`. A package for one machine only goes in `extra_packages` in
   `platforms/<name>.nuon`. One only where an owner logs in, for his lab or on `[lsck0]` alone, goes in
   `owner_packages: {pacman: [], native: []}` in the meta.
2. `dot internal gen` rewrites `mirror/packages.txt`, and lint fails when it is stale.
   `dot internal packages [kind] [--groups g,g --form-factor f]` prints what is declared.
3. Check the mirror serves it, nothing is built on the machine. `pacman -Sp --print-format '%n %r' <pkg>` must print
   `<pkg> lsck0`. On `target not found`, a name new to `mirror/packages.txt` arrives with the mirror's next weekly
   build, Sunday 09:00 Europe/Berlin. Until then `FAILURES.install` says `not on the mirror: <pkg>`. Own pkgbuilds go in
   `mirror/pkgbuilds/`, missing AUR deps in `mirror/overrides.conf`.
4. Run `dot apply --packages`, never `pacman -S` by hand. pacman is root's, so Luca runs it, or his `dot sync` does. An
   agent's `DOT_SYSTEM=skip dot apply --packages` does flatpak, nix and the user layer and leaves pacman pending,
   exit 3.

Without the `homelab` fact, `base/pacman` leaves `[lsck0]` out of `pacman.conf` while the mirror does not answer, so its
packages wait.

## Removing

Delete the name. `dot apply --packages` then removes two kinds of package, each after a yes on `/dev/tty`. A run waiting
there is `l-dotfiles-live-debug`.

1. What the ledger installed and nothing declares any more.
2. Packages installed by hand that no module declares, minus the platform's `packages_keep`, `flatpak_keep` or
   `nix_keep` and `PACKAGES_DENY` in `scripts/lib/ledger.nu`. For flatpak that is apps only,
   `flatpak list --user --app`.

`--yes` skips both questions for pacman. Hand-installed flatpak and nix packages are always asked.

Nothing is removed while a module fails to declare its packages. `dot plan` lists what would go. Flatpaks are unmasked
first and unused runtimes go after. A removed nix package stays in the store until `base/cleanup`'s weekly
`nix-gc.timer` collects generations older than 30 days.

## Supply chain

Every source is pinned and checked.

- pacman uses `SigLevel = Required`, and `[lsck0]` is signed by its own key. Its AUR packages build from AUR recipes, so
  the signature proves the builder, not the recipe. Read the PKGBUILD and its maintainer before adding one.
- Downloads use `fetch-file <url> <sha256> <dest>`, never bare curl or `curl | sh`. Git uses
  `fetch-git <url> <commit> <dir>`, a commit, never a branch or tag.
- PyPI uses `mcp-uvx <name> <pkg>==<version> <date> [argv] <module>`. It builds a venv at apply time with
  `--exclude-newer` set to the date, the pin's upload date or later, since a bare pin leaves dependencies floating. No
  `uvx` at run time.
- node uses a committed `package-lock.json` installed by `mcp-npm` with `npm ci`, like
  `configs/creating/obs/config/mcp`. `npx -y <pkg>@<version>` floats.
- The repo itself. `bootstrap.sh`, the iso stub and `system-apply.nu` refuse a HEAD not signed by
  `SIGNING_KEY_FINGERPRINT`. `dot sync` merges nothing unless origin's head carries that signature.

`scripts/lib/pins.test.nu` runs in `dot test lint`. It fails on a floating source missing from its `EXCEPTIONS`. It
warns on a pin older than 90 days, a pin with no ISO date in a comment on or above its line, like
`# v1.0.3, 2026-09-11`, and an exception matching nothing.

Still floating, fix when touching the module. The lint tracks its own in `EXCEPTIONS` in `pins.test.nu`. These are the
ones it cannot see.

- mason in `configs/programming/nvim/config/lua/lib/mason_packages.lua`, rustup-managed tools, and Claude Code plugins
  other than caveman.
- `configs/llm/vllm` installs `vllm==<release>+<rocm tag>` from `wheels.vllm.ai`, an index without upload times, so no
  `--exclude-newer` and no hash.
- `configs/programming/verification` runs `cargo kani setup`, which downloads its bundle unchecked.
- Toolchains that track their channel by choice. elan's Lean `nightly` in `configs/programming/elan`, the sdkmanager
  package ids in `configs/programming/android`, and act's `catthehacker/ubuntu:act-*` images in
  `configs/programming/act/config/actrc`.
- Game content tracking upstream by design, d2launcher's `mxl-install` and dalamud's `plugin-restore.nu`. For dalamud
  the host, names, versions and the manifest's sha1s are checked.
- AUR `-git` packages in `mirror/packages.txt` build from upstream HEAD. The privileged or always sourced ones are
  `it87-dkms-git`, `python-validity-git`, `endlessh-git`, `oh-my-zsh-git` and `fzf-tab-git`. The fix is an own pkgbuild
  pinned with `#commit=`.
