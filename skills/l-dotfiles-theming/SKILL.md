---
name: l-dotfiles-theming
description: "How dot theme and wallpaper switches recolor the system: wallust templates, module theme verbs, themes/*.json, palette.nu conditioning, dot-theme.service. Load when theming a new program, fixing colors or contrast, or adding a theme. Switching the theme for Luca: l-dotfiles-desktop-control."
---

# theming

`dot theme` recolours Luca's live desktop at once. Ask before running it while he works, and put his theme back, see
Test.

## How a switch runs

A switch picks a palette, renders the templates and runs every module's `theme` verb.

`dot theme <theme|wallpaper|random>` lives in `configs/core/wallust/scripts/wallpaper.nu`. With no argument it opens the
picker. A bare theme name applies `themes/<theme>.json` as written with `wallust cs`, plus its wallpaper and its
optional `"font"` in `$XDG_CACHE_HOME/wal/font.json`. Anything else is a wallpaper under a palette derived from it with
`wallust run`, also when a theme names that file. That covers a file name with extension, a path and `random`. Names
resolve from `~/pictures/wallpapers/` for a user's own, then `~/sync/wallpapers/` for bought ones from
`wallpaper-import`, then `wallpapers/`. Picks land in `$XDG_STATE_HOME/dotfiles/theme-recent.json`.

1. A derived palette is conditioned by `condition-derived` in `palette.nu`. color0 is the background, color8 a grey of
   its hue at 3:1. color4 and color12 swap with the slot holding the picture's hue when wallust put a foreign one there.
   Every slot reaches its `contrast-floors`.
2. `$XDG_CACHE_HOME/wal/nvim_theme` records the theme name, or `pywal` for a derived palette, read by `theme-get`. A
   rerun without a pick, `wallpaper-set`, keeps it.
3. wallust renders `templates/wal/*` to `$XDG_CACHE_HOME/wal/<same name>`, with pywal placeholders like `{background}`
   and `{color0}`. It also renders the other `[templates]` of `wallust.toml`, jinja in `config/templates/` with
   `{{color4}}` and `blend`.
4. `dot internal theme apply` runs every enabled module's `theme [cfg, wallpaper]` verb, in parallel in `meta.deps`
   order, bounded by `THEME_VERB_TIMEOUT` in `scripts/lib/pipeline.nu`. A verb reads `palette-load` with hex `bg`, `fg`,
   `c0` to `c15` and `light`, or `palette-rgb`.

Callers write a request to `$XDG_RUNTIME_DIR/theme.request`. `dot-theme.path` starts `dot-theme.service`, which applies
the newest. `--sync` waits. The run holds `theme.lock`, see `theme-locked` in `scripts/lib/cli.nu`. A full user run
reruns the switch when `configs/core/wallust` or `themes/` changed, stamped in `$XDG_CACHE_HOME/wal/.theme-stamp`. Any
apply reruns the `theme` verb of each module it applied.

`palette.nu` is the one authority. It holds the conditioning and the constants `RADIUS_PX`, `BORDER_PX`,
`OPACITY_SHELL`, `OPACITY_SHELL_LIGHT` through `opacity-shell`, `OPACITY_WINDOW` and `EDGE_ALPHA`. Quickshell recolours
from `colors.json` through `Commons/Palette.js`, its JS port. Live readers like qutebrowser and nvim read
`~/.config/dotfiles/style.json`, written by `style-json`.

## Add a template

A template turns the palette into a color file a program reads.

1. Add `configs/core/wallust/config/templates/wal/colors-<tool>.<ext>` with the placeholders.
2. Point the program at `$XDG_CACHE_HOME/wal/colors-<tool>.<ext>` in its module's `link`.
3. If it needs a reload, add a `theme` verb that pokes it, like `configs/desktop/kitty/mod.nu`.
4. A tool that finds its file by pywal convention, with no path in the repo, needs a row in `READERS` of
   `configs/core/wallust/readers.test.nu`. Otherwise cleanup drops the template as unused.

`dot apply core/wallust` renders a changed template at once.

## Add a generator

A generator is a `theme` verb that writes a program's colors itself.

1. Add a `theme` verb in the program's `mod.nu`, like `configs/core/btop/mod.nu`. dot discovers it.
2. Write under `$XDG_CACHE_HOME/wal/` or render the whole config with `file-text --generated`, like
   `configs/core/herdr/mod.nu`. Never write into a file linked from the repo.
3. If it must run after another module's verb, name that module in `meta.deps`.
4. An editor or diff viewer takes syntax, diagnostic, diff and surface colours from `editor-roles` in
   `configs/core/wallust/scripts/editor.nu`, for the background it draws on. nvim, zed, emacs and delta do.
5. A conditioning change goes into `palette.nu`. Then `configs/core/wallust/scripts/palette.nu js --write` regenerates
   `Palette.js`. `dot test check` compares both on a dark and a light palette.

## Add a theme

A theme is one json file in `themes/`.

`themes/<name>.json` names its other-mode partner in `"pair"`, which `toggle-theme-mode.nu` flips to. It also names a
wallpaper with a public copy in `wallpapers/`. `themes/themes.test.nu` checks the pair and the contrast floors. fg,
color4 and color12 need 4.5:1, dark themes also color7 and color15. Other accents and color8 need 3:1.

## Test

Run this only after Luca's yes.

```bash
cat "$XDG_CACHE_HOME/wal/nvim_theme"; dot internal theme get   # remember the theme, or for pywal the wallpaper
dot theme --sync void
dot theme --sync gruvbox-light
dot theme --sync <remembered theme, or for pywal the remembered path>
```

1. Read `journalctl --user -u dot-theme.service` for errors.
2. Check `$XDG_CACHE_HOME/wal/<file>`, the look with a screenshot via `l-dotfiles-gui-testing`, and light-theme
   contrast.
3. `git status` stays clean.
