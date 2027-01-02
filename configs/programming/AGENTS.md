# programming

- Toolchains install eagerly in `link` (`exec ... --creates` or a plan-time check), so the first build or LSP start
  works offline; never lazily on first launch.
- A package goes into the module that uses it, else the closest catch-all: the package-only `toolchains`, `python`,
  `security` and `infra`, or `vcs`, `devtools` and `http`, which also carry config.
- Formatter configs live in `programming/formatting` and are passed by nvim's conform (from the repo) and Doom's
  apheleia (from copies in `~/.config/doom/formatting`) as the fallback when a project has none, never linked. The
  exception is latexindent and chktex: they and texlab find their configs by path, so those are copied into `~/.config`.
- Emacs is Doom: a pinned checkout in `~/.config/emacs`, the repo's `config/doom/` files copied to `~/.config/doom`, and
  `doom sync` as a step keyed on the pin, `init.el`, `packages.el` and the emacs package. `init.el` stays Doom's default
  apart from the enabled modules; own settings go in `config.el`. The theme verb writes a palette theme and the font
  into the wal cache and reloads a running emacs over emacsclient.
- Owner-only modules (`bugwarrior`, `jai`, `projects`) gate on `owner-unlocked` (`l-dotfiles-secrets-access`).
  `projects` runs after `core/gh`.
- Telemetry off for every agent and editor. One exception, opt-in per machine: `programming/claude`'s `remote_control`
  option, since remote control needs the feature flags that `DO_NOT_TRACK` and `DISABLE_TELEMETRY` switch off; on, both
  are lifted for claude alone. An agent that asks for consent at its first prompt gets the answer declared
  (`programming/hermes`'s `settings`, `telemetry.shared_metrics`), or its unattended sessions hang on the dialog.
- `programming/claude` denies the agent's file tools the credentials (`SECRET_READS_*`: `configs/secrets/keys`, the
  git-crypt key, ssh and gpg keys, tool tokens). A module still reads its secret in its own code; an agent works with
  the names (`l-dotfiles-secrets-access`).
- `programming/claude` themes Claude Desktop through its own mod, `config/mods/wallust-look`: copied to
  `$XDG_DATA_HOME/claude/mods/wallust-look`, loaded by every session through `CLAUDE_CODE_PLUGIN_DIRS`, and painted at
  session start and on a theme switch from the `palette.json` the theme verb writes beside it. `look.test.nu` checks
  every theme paints.
- Editors in use are nvim, Doom Emacs and Zed. VSCodium (vim keys, theme, settings) and JetBrains (toolbox only) are
  backups: no language extensions, LSPs or theme parity are owed to them.
- `offload` (platform fact `offload`: `target` luca-pc, `client` luca-notebook) sends the repo's HEAD and working
  changes as a git ref to a per-client bare repo on the target and runs the command there in a transient unit under a
  sleep inhibitor, so the target sleeps again after. `offload host` is its ssh-called half; the target's address is
  `base/ssh.wake_host`.
    - On the target `worker.nu` (installed to `/usr/local/lib/offload`) is the one protocol every client goes through:
      offer, submit (job JSON; stdin a header line, a streamed image archive pinned by its id, the commit's pack,
      shallow), status, get, cancel, gc, with a per-repo cache keyed by the worker. The lab's builder reaches it as the
      locked-down `labworker` (key and address from `HOMELAB.builder`, forced command `serve`), my devices as my login
      (`offload worker`, and `offload host start` admits through it).
    - Admission is idle-only (`gate.nu`: gamemode, obs output; power) and per-device consent (`consent.nu`'s
      notification, trusted devices revoked from the bar's homelab panel).
    - The kind `arch-packages` (the lab's mirror build) alone has a writable root, podman's default capabilities, up to
      20 h and, with `volume: true`, a directory per client and repo at `/cache` that outlives every job (150 GiB for
      all, gone after 60 days unused). It runs under `base/apparmor`'s `offload-job`: profiles attach by path inside a
      container too, so the host's `tar` or `curl` profile would confine a recipe's.
    - Jobs run in `offload.slice`, each under a sleep inhibitor; a refused one is a line in the job's log and the job
      runs on (labworker's is granted by `config/49-offload-labworker.rules`). `offload-enforce.path` cancels them, the
      worker's and `offload host start`'s runs alike, when the desktop gets busy: the reason in the job's `cancelled`
      file (`offload ls`, `attach`), a line in the journal, a failed unit when one does not stop.
    - `offload forward <service>` puts a target's model socket on this loopback. A client with the llm group holds the
      same port with its own socket: forward refuses a taken port (`--port` picks another), and ssh exits when a forward
      fails.
- `forgejo`: git over https and tea read the token at each use from `/mnt/labtokens/forgejo-desktop.token`, which the
  lab mints and re-mints on its own (`forgejo-credential`, the `tea` shell function); never copy it into `keys/`.
- The Hermes agent's own model is the option `programming/hermes.model` (`delegation_model` for subagents):
  `DOT_SYSTEM=skip dot set programming/hermes.model <id>` then `dot apply programming/hermes`, never `hermes config set`
  or an edit of `~/.local/share/hermes/config.yaml`, which dot rewrites. Whether a model id exists:
  `hermes chat -q ok -m <id> --provider anthropic -Q` answers, a made-up id gives HTTP 404; the picker's list and the
  live `/v1/models` fetch can lag a new id.
