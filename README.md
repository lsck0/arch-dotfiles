<div align="center">
  <h1>Arch Dotfiles</h1>
</div>

The easiest way in is the ISO. Write [Arch Linux-LSCK0](https://mirror.lsck0.dev/iso/archlinux-lsck0-latest-x86_64.iso)
to a stick and boot it, the installer starts on its own. An answer file skips its questions, the example is
`mirror/iso/lsck0.example.nuon`.

The ISO has a [sha256](https://mirror.lsck0.dev/iso/archlinux-lsck0-latest-x86_64.iso.sha256) and a
[sig](https://mirror.lsck0.dev/iso/archlinux-lsck0-latest-x86_64.iso.sig). The signature is by
`88042EFBF5F141C2ACF4697ADD84D7C4053DD354`, the key is `configs/base/pacman/config/archrepo.asc`.

Or install from the official Arch ISO.

```bash
curl -fsSL https://install-linux.lsck0.dev | sh
# same script, if that host is down:
curl -fsSL https://raw.githubusercontent.com/lsck0/arch-dotfiles/master/bootstrap.sh | bash
```

It needs UEFI and erases the chosen disk. Pick the `custom` profile unless you are me. Update later with `dot sync`.

You trust me with root. The install signs my package key into pacman, my `[lsck0]` repo is searched before the official
ones, and `dot sync` runs whatever I sign as root.

These are the first keys you need after login.

| keys            | for                       |
| --------------- | ------------------------- |
| `SUPER+Return`  | terminal                  |
| `SUPER+D`       | app launcher              |
| `SUPER+F1`      | every keybind, searchable |
| `SUPER+,`       | settings                  |
| `SUPER+Escape`  | lock                      |
| `SUPER+SHIFT+E` | power menu                |

![bar with weather and network panels and a fastfetch terminal](showcase/showcase1.png)
![wallpaper picker](showcase/showcase2.png) ![app launcher](showcase/showcase3.png)
![clock and system panels](showcase/showcase4.png)
