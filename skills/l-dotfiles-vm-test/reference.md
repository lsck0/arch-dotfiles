# vm-test reference

How the test VM is built, wired and judged. Constants are at the top of `scripts/lib/vm.nu`.

## VM

The guest is a session VM in Secure Boot Setup Mode.

- It runs on `qemu:///session` with Secure Boot in Setup Mode, using `OVMF_CODE.secboot.4m.fd` with a fresh
  `OVMF_VARS.4m.fd` copy. No TPM, 200 GiB. It boots the iso plus a cd labelled `LSCK0` holding `lsck0.nuon` with
  `unattended: true`, the snapshot bundle and its lfs objects. The stub applies the bundle and execs its own stub, so a
  published iso runs the current installer.
- qemu, pasta, passt, socat and the heavy host steps run at nice 19 and idle io class.

## Network

The guest gets user-mode networking inside a namespace of the user's own.

- The nic is a qemu stream netdev to passt, inside a pasta namespace of the user's own, logged in `network.log`. A
  scenario's blocked cidrs are unreachable routes there. It launches through `pkexec /usr/local/bin/vm-net` from
  desktop/portmaster. That is unprompted via polkit, in group vmnet, so portmaster passes the guest's DoT to quad9.
  Without it, when it is not installed or pkexec is refused over ssh, the plain launch runs and warns. portmaster may
  then block the guest's DNS.
- The guest sees `10.0.2.15/24`, gateway `10.0.2.2`, dns `10.0.2.3` or the scenario's. passt relays dns to the
  platform's `homelab_dns`, split horizon as at home, else 9.9.9.9. It never uses the host's 127.0.0.53 stub.
- Reports go to a socat server, `scripts/lib/vm/serve.sh`, on the first free host port from 8765. The guest reaches it
  as `10.0.2.2:8765` through pasta `-T`, via the answers' `report` url. The chain's end also writes to the virtio
  channel `lsck0.report`, which no guest firewall stands in front of.

## Beacons

Each step of the chain tells the host how it went.

- The iso install beacons `bootstrap-ok` over http and channel and powers off. On failure it uploads
  `/tmp/lsck0-install.log` to `host/upload/bootstrap.log` and beacons `bootstrap-fail`.
- Stages beacon `install-ok|failed` and `config-ok|failed`, from `stage.nu` via `/var/lib/dotfiles-stage/report`.
- The chain's end runs `scripts/lib/stage-report.nu` as root. It collects probes from `scripts/lib/invariants.txt`,
  `dot status --json`, `dot internal backup --roundtrip`, stage log, journals, network and nft state, `/etc/issue.d`,
  `FAILURES.*` and `*.log`. It uploads `logs.tgz` to `host/upload/` and beacons `chain-done`, or `chain-fail` on a
  failed report or a stopped chain. Then it reboots to the passphrase prompt.

## Pass criteria

A run passes when the invariants hold and the stages end the way the scenario says.

Every invariant row must be at its value. `any` rows count only where the scenario's `expect` names them. Also
`backup_roundtrip=ok`, `sshd_installed=yes`, and `mirror_reachable=yes` or a banner naming a `dot` command, which is
`issue_escape=yes`. Then one of these holds.

- Each stage is as the scenario's `stages` say, `ok` by default. There is no `FAILURES.*` line but its
  `failures_allowed` ones, and no error in `status.json` unless every failure line was allowed.
- A chain stopped before config with `chain_stopped=yes`, with its banner and the rows of `scenarios.nuon`'s `stopped`
  at theirs. That is probed after the disarm, so `stage_armed`, `sudo_passwordless`, `keyfile_present` and
  `luks_keyslots` keep their values.

`dot status` FAIL checks print as notes.
