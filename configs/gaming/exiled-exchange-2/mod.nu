use module.nu *

# PoE 2 overlay; its own pkgbuild (mirror/pkgbuilds) runs the AppImage's electron with a desktop entry on PATH.
export const meta = {packages: {pacman: [exiled-exchange-2-bin]}}
