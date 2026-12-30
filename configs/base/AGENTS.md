# base

The system baseline, almost all `system` verbs (root). Root logic that edits live state (crypttab, HOOKS, cmdline, NM
profiles) is a `step`. Subdirs: `apparmor/`, `boot/` have their own AGENTS.md.

- Hardware and host modules return nothing on WSL: `meta.native_only: [system]` (the verbs the engine skips there), or a
  guard in the verb when WSL is one condition of several; their packages are `meta.packages.native`, which WSL skips.
- `pacman`'s system verb runs first so the mirror and key exist before any sync.
- Bypasses are an explicit group or route (`pentest`, `vpn-bypass`, `vmnet` for vm-net's DoT to quad9 only), never a
  loosened global rule.
- `pam`:
    - YubiKey and fingerprint on sudo and polkit, additive to the password. `/etc/u2f_mappings` comes from the owner's
      `configs/secrets/yubikey` module, mapped to the logins in `/var/lib/dotfiles/owners`, never by name.
    - sudo's stack opens with a terminal gate (`TTY_LINE`): a process without a terminal gets no factor at all, so an
      agent's tool shell cannot raise a touch request nobody sees. One that allocates a pty (`script`, a multiplexer
      pane) passes. The sudoers `05-timestamp` pins the per-terminal cache (15 min).
    - Without systemd-homed enabled, `system-auth` loses pambase's `pam_systemd_home` lines (each a failing home1 bus
      activation), kept as `.pre-homed.bak` until homed is on.
    - `faillock.conf` (6 failures, 120 s) is one tally for sudo, polkit, the lock screen and ly. The lock screen's
      fingerprint service exists only where `has-fprint`.
- `networkmanager`, two tiers by gateway MAC (a phone's hotspot, whose MAC changes, by its wifi profile):
    - Home (`home_gateways`, secrets, the install answer) is the homelab's network: homelab routes and split DNS, the
      homelab mirror put back first, the NAS, printers. NM's connectivity probe resolves through the lab DNS. A home
      line is `<mac> <gateway address> <dhcp server identifier>` and needs all three (the MACs were public once); a MAC
      alone only counts as trusted, and not at all once a full line names it.
    - Trusted (`trusted_gateways`, secrets' `keys/trusted-gateways` where `toggle-trust-network` writes while unlocked,
      plus home) only lifts the untrusted-network persona (`untrusted_policy`, whose `off` trusts every routed link). An
      SSID in secrets' `keys/trusted-wifi` is trusted too where the joined profile has a password (WPA-PSK or SAE),
      never an open network of that name; it keeps the random MAC, and `toggle-trust-network` cannot take it back.
    - `/run/trusted-network` feeds the firewall's `trusted_links` sets, tor-router and the persona; `/run/home-network`
      the homelab wiring. The homelab mirror also comes back first on wg0.
    - `toggle-portal` opens a captive portal window for `portal_window_s` (default 300) on every foreign link (the
      dispatcher's `<iface> portal`); off ends it early. `/run/persona-portal/<iface>.json` records it: until its end no
      event starts tor or portmaster, and the first event after an end that never ran (timer gone, suspend, another
      network, a trusted link beside a stopped tor route) runs it. A Tor route picked by hand is stopped for the window
      and started again after it (`/run/persona-portal-tor`), refused where fw-egress would not hold the rest. In the
      window timesyncd alone may send NTP past tor: its servers are looked up at the link's own resolver, like every
      other name then.
    - `ipv4.required-timeout` (20 s) holds a link's `up` for DHCPv4: IPv6 done first left it without a gateway to judge.
    - Under Proton NM withholds a home link's DNS; the persona sets the lab's resolver again with `resolvectl`, for the
      lab's zone only (`home-dns`, on `dns-change` too).
    - The MAC is one per network and boot (`connection.stable-id`), never the hardware one, except on a home wifi
      profile and on ethernet where `home_wired` holds (detected on a desktop or vm): a laptop's wired link is never
      home.
- `ssh` and `nftables`:
    - sshd listens on `base/ssh.port` behind a three-port knock (`base/ssh.knock`, held open for
      `base/nftables.ssh_knock_window`); `sshk` and `wake-pc` knock first, and 22 is the endlessh tarpit.
    - `wake-pc` and programming/offload wake and reach the desktop through one library, `ssh/scripts/wake.nu`
      (`host-wake`).
    - New connections to the port are rate-limited per source (`base/nftables.ssh_rate`); `fail2ban` is off on luca-pc
      and wsl, where that limit stands in for it. tun0 reaches the pentest listener ports only with
      `base/nftables.pentest_listeners`.
    - Host keys are pinned from `keys/ssh-host/<host>/` (`SSH_HOST_KEYS`), so a reinstall keeps the identity; without
      them sshd generates its own and the apply prints the backup command.
- `nftables` fw-egress: under lockdown-tor it fails closed whether tor is there or not; besides tor only pacman's
  download user (tcp 80/443) and resolved (DoT on 853) get out, so a machine without tor can still install it. Once
  tor-router is up everything, those two included, reaches it redirected to loopback with oifname still the uplink, so
  fw-egress accepts loopback by address (`base/tor/tor-router.test.nu` runs both rulesets). The uids are looked up at
  unit start, so nftables never waits on base/tor (lint: `FAIL_CLOSED` in `scripts/lib/gate.nu`).
- `nftables` fw-devtools (always on, every network and policy): loopback connections to the ports other modules declare
  with `devtools-guard` (Chrome DevTools, MCP bridges, local APIs and proxies; `rg 'devtools-guard ' configs` lists
  them, each one `/etc/nftables.d/devtools.d/<module>.nft` from its system verb) get a reset unless their uid is a
  desktop owner's; the unit fills `owner_uid` at start from `/var/lib/dotfiles/owners`, every login's uid (1000
  to 59999) on a machine without an owner. A new owner counts from the next start or reload of `fw-devtools.service`,
  and a port whose module goes leaves the set then.
- `hardware`: `powercap-watts.service` writes the RAPL package draw as whole watts to `/run/powercap/watts` for the bar,
  `energy_uj` stays root-only; a udev rule starts it once `intel_rapl_msr` loads.
- `xdg`: the `$HOME` rules are the root `AGENTS.md`'s. A `RECLAIM` row names the file that shows its tool is installed
  (`program`, also a `meta.inputs` entry); its declared link and target dir wait for that file, so a machine without the
  tool gets no empty dir and link. A dir some other app already wrote there (Proton Pass's `~/.mozilla` without firefox)
  is still moved by `home-dirs`, behind a plain `ln -s` that no declaration records until the tool arrives. It also owns
  the user applications dir's `mimeinfo.cache`, rebuilt when an entry there is newer.
- Owner rollouts here gate on `profile-has secrets` alone, not `owner-unlocked` (ssh's `ssh-add.service` and
  `authorize`, failure-notify's `recovery-drill`): what they need from the secrets is checked at run time (`ssh-add`'s
  `ExecCondition`, `authorize` appends only readable keys), so they work after an unlock without a re-apply. Personal
  files that point at owner state (the NAS bookmark) gate on `owner-unlocked`.
- `keyboard`: no verbs, `scripts/build.nu` builds the qmk firmware into the cache for flashing by hand.
