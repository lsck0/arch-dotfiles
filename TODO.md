# TODO

What still misses the `l-style` skills, from the audit of 2026-12-25. A row leaves with the change that closes it. New
and touched code meets the standard at once.

## Assertions

`l-style-architecture` wants two assertions per function, averaged per file. Counted by grep over `assert`, `error make`
and `fail`, 3 of 418 nu files, 47 of 90 nu test files and none of the Lua, Python, QML and JS files get there. Start
where an invariant guards data:

- `scripts/lib/state.nu`: the atomic writes.
- `scripts/lib/ledger.nu`: what may be removed.
- `scripts/lib/stage.nu`: attempt counters and the disarm.
- `scripts/lib/migrate.nu`: numbering, one run each.
- `scripts/lib/pipeline.nu`: one result per planned module at the end of `pipeline-apply`.
- `scripts/lib/converge.nu`: one outcome per action in `apply-module` that is neither skipped nor drift.
- `configs/base/boot`, `configs/base/networkmanager`, `configs/base/pam`: what decides whether a login or a lockdown
  holds.
- `configs/core/wallust/scripts/palette.nu`, `Commons/Palette.js`: contrast ratios after conditioning.
- `plugins/notifications/Service.qml`, `plugins/clipboard/ClipboardHistory.js`: model and files agree, history under its
  cap.

## Missing tests

- `weather.nu` `alerts-get`: an error body must not replace the cached warnings. Needs a fake `http-fetch`.
- `mirrorlist-update.nu` `homelab-drop`: private in a file root deploys, so export and test it with its next real
  change.
- `configs/creating`: no tests at all.

## Shape

- `eval-plan` and `plan-module` take 9 parameters each. An options record changes the engine's central call.
- `obs-status.nu` sends its websocket requests one by one each second while OBS is active. One RequestBatch would do.
- `print -e` beside `print --stderr`: one spelling. In files root deploys only with their next real change.
- Lines over 150 columns: `git grep -nE '.{151,}' -- '*.nu' '*.qml' '*.js' '*.lua' '*.py' '*.sh'`. Mostly table rows in
  tests, regexes, quotes and embedded scripts.

## Lints `gate.nu` lacks

Each of these rules is checkable and nothing checks it: line width, function length, assertions per file against a floor
that only rises, a login or host name used as a gate, lab addresses outside `platforms/homelab.nu`, a bare download
outside `fetch.nu`, AI attribution, `&&` lists as statements under `set -e`, undefined commands in nu.

## Pins

`dot test lint` lists the pins older than 90 days.
