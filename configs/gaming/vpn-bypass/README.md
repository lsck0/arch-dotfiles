# Games bypass the VPN

Traffic of the `vpn-bypass` group leaves on the physical link while ProtonVPN is up. Everything else stays in the
tunnel.

- `vpn-bypass` is a system group of its own with no members. `newgrp` would hand a member the bypass unasked, and the
  shared `games` gid would hand it to every setgid game, like nethack.
- While `proton0` is up, `steam-launch.nu` runs Steam and its games as group `vpn-bypass` through `games-run`. pkexec
  authorizes it under its own action `dev.lsck0.vpn-bypass.games-run`, from `dev.lsck0.vpn-bypass.policy` with
  `auth_admin`. That is one key touch per Steam start under the VPN, for `games-run` only, never for another pkexec.
  polkit keeps an approval for the asking process alone, and each launch is a new one. Steam's own restarts stay in the
  group and do not ask.
- `games-bypass.nft` marks sockets of group `vpn-bypass` with `0x6761` and masquerades them off the tunnel. The NM
  dispatcher `games-route.nu` points table 100 at the physical gateway with `ip rule fwmark 0x6761 lookup 100`. It
  mirrors main's connected routes for LAN, virbr0 and docker into it, plus the homelab's table 178, with the lab nets
  unreachable behind them as in main. `fw-egress.nft` lets the mark out.

Every failure falls back to the game using the VPN, never to a leak. The fail-closed tools of `base/protonvpn-netns` are
unaffected.
