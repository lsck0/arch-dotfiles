# qemu

- `libvirt`: the default NAT network (192.168.122.0/24) stays off when that subnet is already routed (a nested guest).
  `qemu:///system` asks for the key per client process: several commands go in one `virsh -c qemu:///system` shell;
  everything else uses `qemu:///session`.
- `libvirt` also carries distrobox and podman, and foreign-architecture ELFs (aarch64 first) running through the static
  qemu user mode, registered with the F flag.
- `waydroid`: images, init, container and `persist.waydroid.*` props are system layer.
    - Its `freeform` step keeps its own stamp (`$SYSTEM_STATE/waydroid-freeform`), the one exception to recorded
      actions: the step is declared only while a session runs, and an undeclared step is forgotten, so a `--key` would
      rerun it after every session. Always declaring it pending would leave `dot status` pending without a session.
    - `images/.pins` is no stamp: it names the images in `/etc/waydroid-extra/images`, which outlive engine state, and
      `waydroid-init` waits on it.
- Guest storage and images are not backed up. The VM test is the `l-dotfiles-vm-test` skill.
