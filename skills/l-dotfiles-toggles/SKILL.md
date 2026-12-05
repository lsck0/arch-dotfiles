---
name: l-dotfiles-toggles
description: "Adding or changing a switch in scripts/toggles/toggle-<name>.nu: lib.nu (switch-run, service-switch, exclusive-run), its root half in toggle-root and 49-toggles.rules, quickshell and menu wiring, their test world (quickshell/test/toggles-world.nu). Load when adding or changing a toggle. Flipping one for Luca: l-dotfiles-desktop-control."
---

# toggles

A toggle is one script that flips one thing on Luca's machine and reports its state.

Every `scripts/toggles/toggle-*.nu` answers `get` and `get --json`. The record comes from `status-record` in `lib.nu`
and is `{name, label, state, text, states, on, available}`, with `states` listing the resting state first.
`status.nu [name...]` lists the records and `menu.nu`, `prefix+m` in tmux and herdr, shows them. A new script appears in
both without registration. `get` stays cheap and side-effect free, because `dot set` and the settings window call it. A
script answering `options` shows those rows in the settings window instead. The rows are shaped like `dot set --json`,
see `toggle-font.nu`.

Kinds, with the file to copy.

- on/off through `switch-run` with `on|off|toggle` is `toggle-dnd.nu`. Combining others via `toggle-run` is
  `toggle-focus.nu`. Live app state is `toggle-obs-listen.nu`.
- n-state with `set <value>` and `toggle` through `cycle-next`, states in a const record, switched under
  `exclusive-run`, is `toggle-route.nu`, `toggle-firewall.nu` and `toggle-powermode.nu`. Own `get` and `set` is
  `toggle-theme-mode.nu`.

## Add one

A new toggle is one executable script, plus a root verb when it needs root.

1. Create `scripts/toggles/toggle-<name>.nu`, executable.

   ```nu
   #!/usr/bin/env -S nu --no-config-file
   use lib.nu [switch-run]

   def main [action: string = "toggle", --json] {
       switch-run {
           label: "<Label>"
           is-on: {|| ... }      # bool, no side effects
           on: {|| ... }
           off: {|| ... }
           available: {|| ... }  # optional
       } $action --json=$json
   }
   ```

   Shortcuts are `service-switch <label> <unit> [socket...]` and `radio-switch <label> wifi|wwan`. Sockets that would
   restart the unit stop and start with it. State without a probe uses `state-get`, `state-set` and `state-clear`, and
   `--volatile` resets on boot. An effect that resets on reboot while its state persists answers `reapply`, like
   `toggle-focus.nu`. `configs/core/toggles/services/toggles-reapply.service` runs it at session start.

2. Root work is one `root-run <verb>` per flip, so one prompt at most. It runs
   `configs/core/toggles/scripts/toggle-root.nu` via pkexec. The helper takes no flags and `49-toggles.rules` allowlists
   whole command lines, so a new verb goes into both. Use `VERBS_UNPROMPTED` when it tightens or guards nothing. Use
   `VERBS_LOWERING` when it lowers a guard. That is asked once, then `approval-record` lets the next lowering pass for
   `APPROVAL_MINUTES` in `mod.nu`.
3. Notifications come from `lib.nu`. Keep them consistent.
   - `switch-run` pings quickshell with `toggles changed <script>` and runs one flip at a time, saying "Still
     switching". It skips an `on` or `off` already in that state, and takes `{said: <body>}` from on/off in place of
     "Turned on".
   - An n-state toggle calls `notify` itself and runs its switch as `exclusive-run <label> _apply <state>`.
   - A failure is one critical toast, `notify-failed <label> <cause> --to <state> --now <state>`. `switch-run` sends it
     with the closure's `err.msg`, an n-state `_apply` sends it itself. `root-run` and `service-switch` raise the last
     stderr line as the cause.
   - `TOGGLES_QUIET=1`, set for a combined toggle's parts, keeps the ping and failures and drops the success toast.
4. Only for a dedicated quickshell control, read the state with `ToggleState { script: "toggle-<name>.nu" }` from
   `Commons/ToggleState.qml`. It refreshes on `ToggleEvents.changed`. Bind `active` for a reader only an open panel
   needs. Flip it with `Quickshell.execDetached([Paths.toggle("toggle-<name>.nu"), "toggle"])`.

## Test

Check `get`, flip it twice, then lint.

```bash
scripts/toggles/toggle-<name>.nu get --json
scripts/toggles/toggle-<name>.nu toggle; scripts/toggles/toggle-<name>.nu toggle
nu --no-config-file --ide-check 50 scripts/toggles/toggle-<name>.nu
dot test lint
```

Flipping a real toggle changes Luca's live machine. A security-weighted one flips only after his yes, the list is in
`l-dotfiles-desktop-control`. `configs/desktop/quickshell/test/toggles-world.nu` walks the network, focus and power
state machines against stubs in bwrap sandboxes. `configs/desktop/quickshell/desktop.test.nu` runs it in
`dot test lint`. A new state or transition gets a step there.
