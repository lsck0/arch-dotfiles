---
name: l-dotfiles-quickshell-dev
description: "Editing the quickshell shell in configs/desktop/quickshell (bar, panels, launcher, lock, notifications, OSD): apply and reload loop, logs, qs ipc targets, layer screenshots, offscreen QML harnesses. Load when changing or debugging any shell UI. Driving the live shell for Luca: l-dotfiles-desktop-control; a test shell: l-dotfiles-gui-testing."
---

# quickshell-dev

Layout, UI copy rules, launcher prefixes, reminders and IPC summons are in `configs/desktop/quickshell/AGENTS.md`.
`mod.nu` copies the tree in `config/` into `~/.config/quickshell`, so a live edit there is drift. It runs as
`quickshell.service`.

## Edit loop

Apply, watch the log, fix, repeat.

1. `dot apply desktop/quickshell`. The shell hot-reloads and logs `Configuration Loaded`, but not while the lock is
   held. A new type file, a changed library script, a changed set of inline components or a last reload that failed
   makes the apply restart the shell instead, so ask first.
2. `journalctl --user -u quickshell -f -o cat` names file and line of a QML error. Fix, back to 1.
3. A failed reload is restarted by the next `dot apply desktop/quickshell`. When the shell is still broken or crashed
   after that, the fix is `~/.config/quickshell/restart.nu`. It restarts the unit, kills strays and bakes shaders, and
   it is Luca's `SUPER+SHIFT+r`. It flickers his live bar, so ask first, see `l-resources`, Luca's live session.

## IPC

`qs ipc` lists and calls the shell's targets.

```bash
qs ipc -p ~/.config/quickshell show                  # every target and function
qs ipc -p ~/.config/quickshell call bar list         # panel names
qs ipc -p ~/.config/quickshell call bar toggle <panel>
```

- The bar target is `bar` on the main screen and `bar-<output>` elsewhere, with `open|close|toggle|state|list`. An
  opened panel takes the keyboard, Luca opens one with `mod+b` then a letter. hjkl or arrows move, Tab jumps sections,
  Esc or q closes.
- An `IpcHandler { target: "<name>" }` adds a target. Keybinds reach it through `quickshell_call(target, fn)` in
  `configs/desktop/hyprland/config/hyprland_keybindings.lua`.
- On the live shell an agent only reads with `show`, `list` and `state` unless Luca asked. A `call` that opens or
  toggles drives his screen. Check UI on a test shell, see `l-dotfiles-gui-testing`.

## Screenshot the bar

Reading the live bar's own layer is fine. Anything that opens UI goes to `l-dotfiles-gui-testing`.

```bash
g=$(hyprctl layers -j | jq -r '[.[] | .levels[][] | select(.namespace == "quickshell-bar")][0] | "\(.x),\(.y) \(.w)x\(.h)"')
grim -g "$g" /tmp/bar.png
```

Geometry is logical, the PNG physical. The scale is 1.67 on luca-pc.

## Test new types without the live bar

New types get tested offscreen, away from Luca's bar.

- Non-window types go in a copy of the tree with a test `shell.qml` wrapping them in `Component {}`. Run it with
  `QT_QPA_PLATFORM=offscreen`, a private `XDG_RUNTIME_DIR` and `dbus-run-session` in a `systemd-run --user` unit with
  `-p OnFailure=`, which keeps the failure notifier quiet. Window types fail there with "No PanelWindow backend loaded".
- For a scripted harness, copy `configs/desktop/quickshell/test/media-driver.py`, run by its `desktop.test.nu`. It uses
  an offscreen shell copy, stubbed PanelWindows, fake D-Bus services on a private bus and an `IpcHandler` the test
  drives. The same test loads every bar widget offscreen and runs the JS units in `test/qml-cases.nu`.

## Pitfalls

- Never start a second quickshell in Luca's session. It takes over notifications, and a test lock locks the real screen.
  A test shell runs only in the nested Hyprland, see `l-dotfiles-gui-testing`.
- A QML type file new to the tree, any changed `.pragma library` script, or a changed set of inline `component X:` names
  in a file, `type-file`, `library-js` and `components-changed` in `mod.nu`, makes `dot apply desktop/quickshell`
  restart `quickshell.service` itself through `shell-restart`. So ask Luca before applying it to his live shell. A shell
  whose last reload failed is restarted by the next apply too, `reload-failed`.
- Helper processes keep old code. cava keeps it until a shell restart, `obs-status.nu` until OBS restarts.
