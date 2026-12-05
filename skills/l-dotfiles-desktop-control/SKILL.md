---
name: l-dotfiles-desktop-control
description: "Acting on Luca's live Hyprland desktop the way his keys and bar do: urls and apps, windows and workspaces, media, volume, brightness, theme and wallpaper, notifications, toggles (route, vpn, dnd, night light), quickshell panels, tasks, reminders, notes, screenshots, typing. Load when Luca asks an agent to do something on his screen. Launching only to check: l-dotfiles-gui-testing; changing the shell: l-dotfiles-quickshell-dev."
---

# desktop-control

Everything here acts on the session Luca sees. Do what he asked, nothing beside it, and say what you did. Configuring
the machine still goes through `l-dotfiles`, this skill is for using it.

## Rules

- Act only on a clear ask. Never close, kill or move a window, end media or change a toggle he did not name.
- Toggles with security weight need his yes. Repeat the change back and wait for it. They are `toggle-route`,
  `toggle-vpn`, `toggle-firewall`, `toggle-trust-network`, `toggle-portal` and `toggle-anonymous-socks`.
- Never type passwords or secrets, never answer a sudo, polkit or YubiKey prompt. Those are his. A toggle with a root
  half fails without his touch. Report it, never retry around it.
- He is away when the screens are off or the lock is up. Screens off means `dpmsStatus` false in `hyprctl monitors -j`.
  The lock is up when `qs ipc -p ~/.config/quickshell call lock isLocked` prints `true`. Queue the request and tell him.
  Never unlock or wake.

## Open things

Urls, apps and files open the same way his launcher opens them.

| ask              | command                                                                                  |
| ---------------- | ---------------------------------------------------------------------------------------- |
| a url            | `xdg-open '<url>'` (a new tab in the running Firefox)                                    |
| an app           | `uwsm app -- <command>` or `uwsm app -- <id>.desktop` (its own scope, like his launcher) |
| a file or folder | `xdg-open <path>`                                                                        |
| a startpage link | the `lab-<route>` commands in `~/.local/bin` (`lab-grafana`, `lab-mirror`, ...)          |

## Windows and workspaces

Windows move through Hyprland's dispatchers, which are Lua, `hyprctl dispatch '<lua>'`.

```bash
hyprctl clients -j | jq '.[] | {class, title, address, workspace: .workspace.id}'   # what is open
hyprctl dispatch 'hl.dsp.focus({ window = "address:0x..." })'
hyprctl dispatch 'hl.dsp.focus({ workspace = 6 })'
hyprctl dispatch 'hl.dsp.window.move({ workspace = "3", follow = false, window = "address:0x..." })'
hyprctl dispatch 'hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle" })'
hyprctl dispatch 'hl.dsp.window.float({ action = "toggle" })'
```

Which workspace sits on which monitor is `desktop/hyprland.workspaces` in `platforms/luca-pc.options.nuon`. Close a
window only when he asked. Focus it, then run `$DOTFILES/configs/desktop/hyprland/scripts/window-close.nu`, which acts
on the focused one.

## Media, sound, screen

- `qs-media-key play-pause|next|previous|stop|volume-up|volume-down|volume-mute|mic-mute|brightness-up|brightness-down`
  acts as his keys, with the OSD. `playerctl -l` lists players.
- Exact values. `wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.4`, or `5%+`, and `wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle`.
  The mic is `@DEFAULT_AUDIO_SOURCE@`. Brightness is `qs-monitor-brightness get <output>` and
  `qs-monitor-brightness set <output> <percent>`.
- Theme. `dot theme <theme|wallpaper|random>` recolours everything at once. Dark and light is
  `$DOTFILES/scripts/toggles/toggle-theme-mode.nu toggle`. Remember the current one first to put it back, see
  `l-dotfiles-theming`, Test.
- Look at the screen with `grim -o DP-2 /tmp/shot.png` for the main one, or `-o DP-1`, cropped to what you need. It
  shows whatever he has open. His own screenshots land in `~/pictures/screenshots` and the clipboard.

## The shell

The bar, panels and notifications answer `qs ipc`.

- `qs ipc -p ~/.config/quickshell show` lists targets. For panels, `call bar list`, then `call bar toggle <panel>`. The
  launcher on a mode is `call appsearch openWith '+ '`.
- Notify him with `notify-send -a system-agent '<title>' '<body>'`. dnd holds it. `call notifications dismissAll` moves
  every toast into history.

## Toggles

`$DOTFILES/scripts/toggles/status.nu` prints every state as JSON. Read it before and after. Each toggle is
`$DOTFILES/scripts/toggles/toggle-<name>.nu`. On/off ones take `on|off|toggle`. n-state ones take `set <value>` or the
state as a subcommand. Route takes `direct|proton|tor|offline`, firewall `permissive|default|restrictive`, powermode
`auto|balanced|performance|power-saver`.

## Tasks, reminders, notes

These land where his own capture keys put them.

- Task. `qs-capture task <words>` takes taskwarrior syntax, `project:`, `due:`, `scheduled:`, `priority:H`, `+tag`.
  Query with `task next`.
- Reminder. `qs-capture remind <90|10m|2h|1h30m|15:00> <message>`, then `qs-reminder list --json` and
  `qs-reminder cancel <unit>`. They survive suspend and reboot. A fired card takes `call alert dismiss` or
  `call alert snooze <minutes>`, on the newest.
- Note. `qs-capture note <words>` appends to `~/sync/notes/inbox.md`.
- His agenda's calendar is `task-calendar events`.

## Typing and acting inside a window

`wtype '<text>'` types into whatever has focus. `wtype -k Return` sends a key, `wtype -M ctrl l -m ctrl` a chord.

Never send a SUPER chord through wtype. Its virtual keyboard's first key goes out as keycode 9, and Hyprland matches
binds by keycode. So `wtype -M logo -k F1` ran SUPER+Escape and locked the screen. Reach a bind's action through
`hyprctl dispatch` or `qs ipc`.

Check the focused window first with `hyprctl activewindow -j`. Never type into a terminal or a password field. No
pointer automation, `ydotool.service` runs only while `mouse-jittering` does. `dictate`, on `SUPER+ALT+v`, is his voice,
not an agent's tool.

Inside an app or page, go in this order, and say which before you start.

1. The MCP server its module registers, when one is connected. That is obs-mcp, inkscape, audacity, or playwright for a
   page.
2. The app's HTTP API where it has one, like ComfyUI.
3. Firefox's web console. ctrl+l, ctrl+shift+k, one short line, Enter. F12 closes it.

Some things do not work. Keys typed at a page hit its shortcuts unless a text field has focus. Firefox blocks
`javascript:` in the address bar. A GTK portal file dialog ignores Enter from `wtype`.
