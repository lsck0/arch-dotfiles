# desktop/quickshell

Before any edit here load `l-dotfiles-quickshell-dev` (reload, logs, screenshots), and `l-style-ui` for anything seen on
screen.

- `config/shell.qml`: one `Bar` per screen, loads `plugins/Plugins.js` (summon ids), owns the `shell` and `discord` IPC
  targets; every other target lives in the plugin or `Commons/` singleton it drives.
- `plugins/<feature>/`, `Commons/` (singletons: palette, style, audio, battery, tasks, timers, calendar, notes), `Ui/`
  (shared widgets), `scripts/`, `services/` (`AppLibrary`, `AppSearch`), `shaders/` (baked by `restart.nu prepare`),
  `sounds/`. The QML test harness is `../test/qml-test.nu`, outside the installed tree.
- `scripts/` holds helpers the plugins call by path. Only those a keybind, skill or terminal runs are on PATH, as
  `qs-<name>` (`link-commands --prefix` in `mod.nu`). `scripts/lib/shell.nu` holds their action notification, bounded
  IPC call, atomic state write, JSON progress lines, timer epochs and the checkout (`dotfiles-repo`);
  `Util.actionNotify` is the QML side of the notification.
- IPC: `quickshell ipc -p ~/.config/quickshell show` lists every target; panels open with
  `quickshell ipc call shell summon <id> <json>` (`{}` without a payload; the argument is required) or
  `quickshell ipc call bar open <panel>`. A function that acts answers `ok` or why it did not (unknown id, bad payload,
  bad value, client not running); callers match `ok` alone.
- Settings window (`plugins/settings/`): a UI over `dot set --json` and `dot status --json`; MACHINE (the platform
  file's keys, `fixed` ones read only), quick toggles (led by an open block: the keybind list, wallpaper and theme
  pickers, found by search too), appearance (every module's `group: appearance` options, kept out of their own
  sections), system, then every module's options, desktop's group first, a group's enable-only modules folded into one
  `modules` section. A user option's tag names its layer (this machine, everywhere; CTRL+T flips it), a multi-state
  toggle is a choice run through its `set <state>`, `editor: monitors` gives the monitors option a field row per hyprctl
  output. `desktop.test.nu` covers `Schema.js`.
- Bar tray: pinned icons, then the drawer; unpinned icons past its cap and hidden ones fold into one `+N` slot that
  opens the manage popup, so a hidden icon can always come back.
- Options in `mod.nu` reach the shell as generated json beside the tree (`bar.json` the bar layout, `pomodoro.json`, and
  `prefs.json` for the rest: QML through the `Prefs` singleton, the nu helpers by opening it) and the `fx` section of
  `theme.json`; its other knobs stay in the repo copy.

## UI language

One look for every surface; the shared component owns it, a caller never restyles one. `l-style-ui` exempts this look
(caps, separators, monospace, glow, borders, weight on selection); its other rules hold here too.

- Material: colors from `Colors.qml`/`Theme.qml` tokens only; `Ui/GlassCard.qml` the one card, `Ui/ScrimLayer.qml` the
  one dim behind every overlay, one at a time: an overlay opening dismisses the open one (`Overlays`), a `stacked` one
  (the polkit prompt) rises above it; `HudFrame` corners mark only a card's outline or the cursor row, never static
  content. Text is never faded with `opacity`: dim is `Colors.textDim`. A `*Text` colour on a row the cursor or pointer
  lights goes through `Colors.textOnRow`.
- A selection, an on row and a warning are a tinted fill in an even outline on all four sides; never a bar along one
  edge.
- Shape is fixed: square rows, fields and buttons, chamfered cards with corner brackets. "Calmer", "zen" or "comfy"
  means room, softer contrast and slower motion, never rounding.
- A review or cleanup does not fold, reorder or restyle a panel; it proposes that with a before and after image first.
  The homelab panel stays flat with open sections.
- Translucency yields to reading: text on glass is checked over a bright, busy wallpaper.
- State colours are one scale from palette.nu's `SEMANTIC_HUES`: `Colors.ok`, `warn`, `severe`, `urgent`, plus `live`
  (on air) and `capturing` (a recording), each with a `*Text` form. An armed confirm is `warn`, mute is `textDim` with
  the slashed glyph, accent marks only focus and selection, a normal reading is plain text. A value tinted warn or worse
  also carries `Colors.alertMark` (` !`); `StatRow`, `MetricRow` and the bar's stats add it from their tint.
- Casing belongs to the component, sources are written in sentence case: titles, section headers, field labels and
  actions (buttons, chips, menu rows) render UPPERCASE; values and states stay lowercase (`sleeping`, `online`, `[on]`),
  acronyms and names keep theirs (Wi-Fi, NVMe), so a chip holding a name (a player, scene, device, app action) does too.
  A unit never sits inside uppercased text: it goes in the mixed-case `suffix` of `HudTitle` or `PanelSectionHeader`.
- Brackets: accent bold `[KEY]` means a key, only in `KeyHints`; tags (`[detected]`, `[everywhere]`) are plain
  `Colors.textDim`; `[on]`/`[off]` are a toggle's value; a title's count is `[n]` or `[i/n]`.
- Separators: `::` adds a qualifier, never "or"; `/` joins alternatives and parts of one total unspaced (`3/3`,
  `15.4/31G`), `/` two separate readings; `--` unknown.
- Numbers: durations compact (`45s 17m 8h 2d`, never `min`); sizes `Util.bytes` (`340K`, `2.0G`); counts `85k`, `35.5M`;
  physical units spaced (`20 W`, `1042 hPa`); percent unspaced.
- No explanatory help sentences: short labels, values, key hints and terse empty states (`> NO TRAY ICONS`) only.
- Keys, every overlay: arrows move within a list, TAB between panes or views, ENTER runs the primary non-destructive
  action, ESC peels one layer (confirm, edit, filter, close). A destructive action arms first, confirming with
  `[Y/ENTER] <verb> [N/ESC] keep` and ignoring key autorepeat (`Ui/ConfirmArm`), or offers undo (Tasks: DEL deletes,
  CTRL+Z restores). Hints show only keys that act in the current state.
- Hover panels stay compact: a reading appears once per panel (a number with a sparkline or a gauge, not both), empty
  sections, zero readings and one-point sparklines hide, a long list caps with a `PanelRow` expand row
  (`trailing: "+N"`), about 1000 logical px a panel.
- An action on a list row (forget, remove) is visible without hovering. A hover-only control reads as a missing feature.
  It arms through `ConfirmArm` and also answers `DEL` and right click.
- A control I look for in a fixed place (trusted network, firewall, route) stays visible always. When there is nothing
  to switch it is greyed out and says why through the toggle's `text`. A row that comes and goes with state reads as a
  missing button. Only an offer that makes no sense otherwise (lift a charge limit that is not set) and a widget with
  nothing to report (agent usage at zero) hide, gated on the toggle's `available` or the data itself, not on a guess
  from related state.
- A prompt that waits for an answer (polkit) does not close on a click outside it: set `modal` on `OverlayCard`. A stray
  click otherwise cancels the action without a word.
- UI for a toggle (bar panel chips, rows) flips its highlight at the press and shows a spinner in the control until the
  script reports back; the state is read again for that one toggle (`status.nu <name>`) and then drops the guess, which
  also reverts a failed flip. Waiting on the full `status.nu` re-read before the highlight moves is too slow.
- Launcher prefixes: `=` calc, `>` run, `@` windows, `?` keys, `:` clipboard, and the capture modes `+` task, `!`
  reminder, `#` note (through `scripts/capture.nu`), `*` screen (hyprland's `screenshot.nu` and `record.nu`, each row's
  line and keys read from its binds, run once the card has faded out); `appsearch openWith '<text>'` opens it on a mode
  (SUPER+i, SUPER+SHIFT+i for `!`).
- Reminders (`scripts/reminder.nu`): transient wall-clock timers plus one record each in
  `$XDG_STATE_HOME/quickshell/reminders`, which `quickshell-reminders-rearm.service` re-arms after a reboot or logout.
- The tree (`config/`, paths above relative to it) is a managed copy: edit the repo, `dot apply desktop/quickshell`;
  `restart.nu` (SUPER+SHIFT+r) restarts the unit. Apply never restarts the live shell: a change hot reload cannot take
  (a new type file, a `.pragma library` script, renamed inline components, a failed reload) leaves a `quickshell:` note
  on every apply until the unit has restarted (`restart-due` in `mod.nu`).
