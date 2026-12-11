---
name: l-dotfiles
description: "Every change to this machine goes through ~/projects/arch-dotfiles and its dot command. Load before installing a package or tool (pacman, pip, npm -g, cargo, flatpak, curl | sh), adding a service, timer or udev/polkit rule, editing /etc, ~/.config or ~/.local/bin, putting something on PATH, when any project needs a machine change, or working in that repo. Topics: the l-dotfiles-* skills."
---

# l-dotfiles

Nothing on this machine is changed by hand. The repo's `AGENTS.md` is the index. It has the layout, commands,
conventions and the table of `l-dotfiles-<topic>` skills. From another project, follow `MACHINE.md` and message the
`arch-dotfiles-*` session with the exact need. Code and docs here follow `l-style`, tests `l-style-testing`.

## Making a change

Every change goes through a module, gets applied, then passes lint.

1. `dot explain <path|package>` names the owning module.
2. Edit that module in `configs/<group>/<module>/`, or an option in `platforms/<name>.options.nuon`. A new one is
   `l-dotfiles-add-module` or `l-dotfiles-add-package`.
3. `DOT_SYSTEM=skip dot apply <group>/<module>` converges its user layer. The `system` verb needs root.
   `dot plan --system <group>/<module>` shows what root would do. Luca runs `dot apply --system`, and his next
   `dot sync` enters root for it too. Exit 3 means the system part is pending, not failed.
4. Run `dot internal gen` when packages, options or modules changed, then `dot test lint` and `dot test check`. Fix and
   rerun until clean, then report.

## Gotchas

- Never edit a file while a `dot sync` runs. It evaluates the checkout live, then commits it. Wait with
  `pgrep -f 'nu --no-config-file \S*(scripts/dot[.]nu|scripts/lib/dot-cli[.]nu|bin/dot) sync'`, since dot.nu hands sync
  to dot-cli.nu. A loose `pgrep -f 'dot.nu sync'` matches the waiting shell itself and never ends.
- Renaming or deleting a file that `~/.local/bin` or a unit links into the repo leaves the command dangling until its
  module's user layer is applied. `scripts/` is the module `scripts`. `find ~/.local/bin -xtype l` lists them.
- A comment-only edit of a file the system layer deploys still changes its hash. The next sync enters root and runs the
  file's `--then`, a restart. No cosmetic edits to deployed files.
