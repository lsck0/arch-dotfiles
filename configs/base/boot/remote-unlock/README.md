# Remote LUKS unlock

Wake the machine, ssh into the initramfs and type the LUKS passphrase. tinysshd listens there on port 2223. The console
prompt stays as the local fallback. Units carry `ConditionPathExists=/etc/initrd-release`, so they never run on the live
system.

Enable it per machine in `platforms/<name>.options.nuon` with `"base/boot/remote-unlock": {ssh_unlock: true}`. Add
`wifi: true` to also join the home wifis from `configs/secrets/keys/wifi`. The module then declares its packages itself.
Unsetting the option and running `dot apply` removes it again.

It reads these secrets.

- `configs/secrets/keys/wifi` holds the home wifi keys, used only with `wifi: true`. It is in the module's
  `meta.secrets`.
- `configs/secrets/keys/ssh/public.asc` is the only key allowed to log in. It is in the module's `meta.secrets`.
- `configs/secrets/keys/initramfs-ssh/<host>/sshkeydir/` holds the initramfs host key, its `.ed25519.sk` is in the
  module's `meta.secrets`. If it is absent, the first apply generates one and prints the backup command. Copy it, then
  `chown` the copy to your user so `dot sync` can commit it.

Here is how you use it.

```
wake-pc                      # or on the LAN: ssh root@<router> wol-pc (ssh's wake_router host)
ssh -p 2223 root@<pc-ip>     # type the passphrase, boot continues
sshk <user>@<pc-ip>          # the real sshd on base/ssh.port afterwards
```

`Ctrl-C` at the prompt opens the initrd shell menu. `journalctl -b -t shell` shows its log.

Test the first reboot at the machine, so the console fallback is at hand.

With `wifi`, the image on the unencrypted ESP carries the home wifi keys. Whoever holds the disk can join that wifi.
