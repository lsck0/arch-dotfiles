# TODO

Findings from a log pass on 2026-12-03 (luca-pc, generation 878). `dot status`: 0 FAIL, 5 notes.

- `secrets`: recovery drill never recorded (RECOVERY.md "Test it", then `dot secrets audit drilled`). Luca's, needs
  the YubiKey.
- Preserved files (reviewed 2026-12-04): all 19 are pre-dot states, safe to drop. 18 root ones are install-day package
  defaults or bootstrap edits (`/var/lib/dotfiles/preserved`), the user one is Fluxer's own autostart entry that
  `base/xdg` hides. Luca's: `sudo rm -r /var/lib/dotfiles/preserved/etc`, `rm -r ~/.local/state/dotfiles/preserved/home`.
- nvim `vim._core.ui2` threw `ui2/messages.lua:284: attempt to get length of local 'curline' (a nil value)` 3 times
  (2026-11-28 twice, 2026-11-29), none since. Still unguarded on nvim master, no upstream issue. Next hit: file it
  upstream with the message that triggered it, or drop ui2 (`configs/programming/nvim/config/init.lua:5`).
- Code review, comment cleanup (2026-12-04): all landed. Left over:
  - Quickshell changes restart the live shell (`Schema.js` is a `.pragma library`): `dot apply desktop/quickshell`
    when convenient.
  - Root entry positionals (`main apply <sha> <stage> [run]`, `main adduser <name> [profile]`): the first run after
    sync goes through the old flag form once; not yet exercised against the real root copy.
  - `initrd-wifi@.service` (udev-started per wireless interface): no VM scenario boots it (the VM has no wireless and
    the notebook preset has secrets locked). Check at the next luca-notebook reboot, console at hand.
- Test consolidation (2026-12-04): `sim.test.nu` (plan/apply/status over fixture modules, offline, `DOT_NOW`),
  `props.test.nu` (seeded properties, `PROPS_SEED`), `shells.test.nu`, `desktop.test.nu`, `nvim.test.nu`; 50 tests
  folded in. Still separate, not yet reached by a strong test: most of pipeline, converge, run, module, cause,
  bootstrap and pipeline-cli tests; the pure halves of doctor, online, homelab, offload, ollama, audit, vendor,
  agent-guard, home-network; firefox, gtk, idle-guards, kdeconnect, printing, qutebrowser, tablet, toggle-root.
  `DOT_LINK_PROBE_BOUND` not added (no scenario needs it).
- amdgpu logs `DC: Failure: pipe_idx[N] syncd with disabled master pipe_idx[0]` on display changes (twice on
  2026-12-02). Kernel side, no visible effect seen; watch for flicker or a lost output.
