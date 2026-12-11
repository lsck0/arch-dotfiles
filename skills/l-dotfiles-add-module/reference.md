# add-module reference

Signatures are in `scripts/lib/module.nu`. Read its doc comment above a helper before using a flag not shown here.

## Declarations

A verb returns these, and the engine applies the difference.

- Sources, written `<src>`, `<file>` or `<script>`, are relative to the module dir. `config/...` is for what is
  installed, `services/...` for systemd units and drop-ins, `scripts/...` for what runs.
- Files
    - `file-copy <src> <dest> [--then]`
    - `files-into <dir> <src...>`
    - `file-text <dest> <text> [--generated] [--in-place]`. `--generated` outputs are rewritten without a drift check.
    - `file-render <src> <dest> {KEY: v}` fills `@KEY@`.
    - `file-link`, only where the app reads the repo live.
    - `skills-link <root>` links its `l-*` dirs into every installed agent harness. `skill-dirs <root>` lists them.
    - `link-commands <file...>`
    - `json-merge <file> [(json-set [k] v) (json-delete [k])]`, or a record of top-level keys.
    - `ini-merge <file> {section: {key: v}} [--missing-only]`
    - `desktop-override <id> {|text| ...}`, with `desktop-set {Key: v}` inside.
    - `desktop-exec <id> <cmd> [--command] [--args] [--env-vars]` rewrites its `Exec=` lines.
    - `shell-aliases <name>` installs the module's `config/aliases.nu`/`config/aliases.zsh`. A tool's aliases live with
      the module declaring the tool, never in core/nushell or core/zsh.
- MCP
    - `mcp-servers {name: spec}` registers with Claude, Gemini, Copilot and Hermes, each in its format. null drops one.
    - `mcp-command <name> <script>`
    - `mcp-uvx` is a pinned PyPI server in its own venv.
    - `mcp-npm <name> <dir> <prefix>` runs `npm ci` on the committed lock.
- Rules
    - `udev-rules <src> [trigger args...] [--then]`, reloaded and triggered by
      `udev-reload [trigger args...] [--and <cmd>]`. `udev-reload` is also the `--then` of any other file udev reads.
    - `polkit-rules <src> [--name] [--values {KEY: v}]`
- Units, with sources in `services/`
    - `unit-file <src> [--name] [--values {KEY: v}] [--enable --now]`, like
      `unit-file services/foo.service --enable --now`.
    - `unit-timer <name> <description> [--calendar] [--boot] [--startup] [--every] [--delay] [--accuracy] [--ac-power] [--service [--values {KEY: v}]] [--enable --now]`.
      A calendar adds `Persistent=true`. `--service` also installs `services/<stem>.service`, rendered with `--values`.
      `--ac-power` adds `ConditionACPower` and emits `99-<timer>-ac.rules` stopping it on battery, system layer only.
    - `ac-power-rules <name> ...<units>` is that rule for any units, `99-<name>-ac.rules`.
    - `unit-enable|unit-disable|unit-mask <name> [--now]`
    - `unit-switch <name> <bool> [--now]`
    - `unit-restart <name> [--reload] [--if-running]` is the one `--then` for a unit. It skips a unit not installed yet.
    - `dropin <unit> <src> [--name] [--values]`, like `dropin x.service services/foo.conf`, installed as `foo.conf`
      unless `--name`.
    - `user-hook <name> <script> --watch [paths] [--permanent] [--no-brake]`
    - `unit-sandbox <unit> [--then]` writes the `<unit>.d/sandbox.conf` hardening drop-in, read-only system, no home, no
      privilege gain, kernel and cgroup state untouchable. A unit needing `ProtectHome=tmpfs` or `read-only` keeps its
      block inline.
- Groups
    - `group-system <group> [members]` writes a sysusers.d file.
    - `group-admins <group>` puts every wheel member in it.
    - `group-members-remove <group>` takes everyone out of it, for a group whose membership would grant without asking.
- Fetch
    - `fetch-file <url> <sha256> <dest> [--extract <member>]`
    - `fetch-git <url> <commit> <dir>`
    - Both are recorded with `--creates <dest>` and a `--key` of the pin: a deleted dest or a new pin fetches again, and
      an evaluation that finds a checkout off its commit checks it out again. `--network` only while due.

## Actions

Actions run commands, and the record makes them run once.

- `exec <name> [argv]` and `step <command> [args]` are recorded with any of `--creates <path>`, `--key <string>`,
  `--done` or `--undo [argv]`. A `step` is an own export, run at apply time. `--key` reruns when the key changes, like a
  version or a hash the module computes. `--done` is an eval-time "already so", `--done=($ref == $COMMIT)`.
- `--undo` runs from the state dir, before the module's other actions, once the verb no longer returns the action. That
  is the module off or gone, but also a verb returning `[]` on a passing condition. So never leave an action with an
  undo out because secrets are locked. An undo whose command is gone counts as done.
- Name an action by its version and a bump replaces it, the old undo first,
  `exec $"flux-toolchain ($channel)" [...] --undo [rustup toolchain uninstall $channel]`.
- `--network` makes it pending when offline, checked by one HTTPS probe per run, or on the remote's 5xx, 429 or an
  unresolvable name. It reruns on the next apply. `--requires <path>` keeps it pending while an earlier download's path
  is missing.
- Pending by hand. A step that cannot go on yet does `exit $EXIT_PENDING` with its reason as the last line, like
  `programming/forgejo`. It is not recorded.
- Timeouts. An action and its process tree are killed after 20 min, `STEP_TIMEOUT`, and `--timeout <duration>` gives
  longer. A `--then` is killed after 5 min, a verb's evaluation after 2 min.

## Reactions

A `--then` runs once per module run after every action, however many declarations carry the same argv. When it fails it
fails all of them, so they retry. `then-step <command> [args]` runs one of the module's own exports as the reaction,
like a reload with its own checks in `desktop/hyprland`. `exec --then [argv]` runs after that exec went through.

## Helpers

These read state for a verb.

- `xdg config|data|cache|state|runtime ...parts`
- `unit-dir`
- `process-running <name>` gates a reload in `theme`.
- `group-exists <name>`
- `package-version <pkg>` is the upstream version without epoch and pkgrel, null when not installed.
- `palette-load` is for `theme`.
- `recorded-hashes` is what dot last wrote per path.
- `SYSTEM_STATE`, `SYSTEM_REPO`
- `sync-link <live> <synced> <module> [--same]` is a step's body. The live dir becomes a link into `~/sync` while it is
  absent or empty, or with `--same` identical to it. Else a note asks for a hand merge.

## Option keys

`type`, `default` and `doc` are required. The rest are optional.

- `label`, `group`, `choices`
- `choice_labels` is a record from a choice to the name the settings window shows for it, for ids.
- `ordered` makes a list option with choices a sequence. The settings window appends a pick, which may repeat, instead
  of switching a set.
- `pattern` is a regex a string value matches, checked by `dot set`.
- `min`/`max`/`step`
- `apply` defaults to relink.
- `scope` defaults to machine.

## Failures and alerts

A failure reaches Luca once, and only when something is wrong. User services get `OnFailure=failure-notify@` from
base/failure-notify's global drop-in. Never set `OnFailure=` empty except for a test run. A failed system unit reaches
him through `system-notify`.

A health check is one closure in `checks-run` in `scripts/lib/doctor.nu`. `doctor-check` notifies it hourly, once per
new set of findings. It reports `ok` on a healthy machine, and its `*.test.nu` tests that case. It reports `note` for
information, `todo` for a step that is due like an apply or a reboot, and `FAIL` only for a fault he must fix.

Never swallow an error with `| complete | ignore` or `try {} catch {}` without logging it or raising it as pending. A
quiet branch is only for an expected state, with a comment saying which.

## What root runs

Root runs a module's `system` verb and `packages` hook. It runs `detect` only of a module such a one names in `deps` or
`reads`, see `modules-root-run` in `scripts/lib/modules.nu`. The root copy holds every `.nu` file but other files only
of root-run modules. So a `system` verb reading another module's data file needs that module root-run.

## Drift and app state

- A managed file the app later edits is drift. It is kept until `dot module adopt <file>` takes it into the module, or
  `dot module reset <file>` puts the module copy back with the edit preserved aside.
  `dot apply --force <group>/<module>` resets all.
- An app that saves over its copy, like OBS or save-on-exit apps, needs a `backup` verb carrying the live file back.
  `dot sync` runs it. Strip theme output in it.
- Per-machine state like resolution, devices and logins goes to `host-file <dir> <file>`, which is
  `<dir>/<host>/<file>`. `restore` reads `host-seed <dir> <file>`, its own copy, else `<dir>/<file>`. A credential uses
  only `host-file`.
