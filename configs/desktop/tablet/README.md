# Graphics tablet

This drives the SZ PENG YI T1161 graphics tablet, USB `08f2:6811`. No kernel driver handles this pad, so
`tablet-driver.py` reads it over hidraw and republishes a clean uinput tablet. udev hides the kernel's nodes through
`71-graphics-tablet.rules` and starts `tablet-driver.service` on plug-in.

It runs in userspace because the pad has these quirks.

- It boots in a shrunken mode. A feature handshake on report 8 toggles modes, and that is neither idempotent nor
  readable. So the driver always sends it and re-toggles when the reports have the wrong format. From power-on one
  handshake gives the pen as report 9, a second gives big-endian report 6, which looks like a dead tablet, and a third
  gives report 9 again. A USB reset keeps the mode, so it does not help.
- Two pen interfaces share one name, and the dead one wins the plain name.
- X only spans 16384 to 32767, so the driver rescales it.
- It rarely reports pen-lift. Silence longer than `PROXIMITY_TIMEOUT_S` counts as lift.
- Pressure can't tell hover from contact, so pressure follows the tip switch.
- The 14 buttons arrive only in vendor report 1, which no kernel driver decodes.
- The express keys sit on a second device, a keyboard. libinput makes extra keys on a USB tablet a pad, and a pad's
  events only reach an app that grabbed it.

The buttons come in report 1 on interface 2 as `01 80 <in range> 00 <mask4> <mask5> 00 00`, a momentary bitmap.

| bits                 | published as                           |
| -------------------- | -------------------------------------- |
| `mask5 0x20`, `0x10` | `BTN_STYLUS`, `BTN_STYLUS2` on the pen |
| `mask4 0x01..0x80`   | `F13..F20` on `SDD Tablet T1161 Keys`  |
| `mask5 0x01..0x08`   | `F21..F24` on the same keyboard        |

Bit order may not match the physical layout, so press each key and watch the F-code. Bind them like any key, for example
`hl.bind("F13", hl.dsp.exec_cmd("..."))` in `hyprland_keybindings.lua`. The first express key sends `F13`, which
Hyprland gives TeamSpeak as its push-to-talk, see the keybinds in `FEATURES.md`.

These check that it works.

```bash
test/test-driver.py                  # offline decode test, also in dot test lint (tablet-driver.test.nu)
systemctl status tablet-driver
scripts/verify-mapping.py 30 DP-2     # sweep the whole pad
libinput list-devices | grep '^Device.*T1161'   # exactly two virtual devices
```

Calibrate at the pad as root. It writes `/var/lib/tablet-driver/calibration.json`. Delete that file for the defaults.

```bash
sudo systemctl stop tablet-driver && sudo scripts/tablet-driver.py --calibrate 20 && sudo systemctl start tablet-driver
```

Some traps when changing it.

- The output mapping is `input:tablet:output` in `hyprland_input.lua`. It is global, never per device, since the
  compositor's `-1` suffix on the two pen interfaces is unstable.
- `hyprctl keyword` fails on the Lua config. Use `hyprctl eval` or edit the Lua.
- In udev, `ATTRS`/`KERNELS` keys must match one parent. libinput unions `ID_INPUT_*` of the event node and its parent.
- After a rules change, reload is not enough and `USBDEVFS_RESET` keeps the old nodes. Unbind and rebind the usbhid
  interfaces, or replug, then restart the driver.
- OpenTabletDriver's modprobe.d file neuters `hid_uclogic` and `wacom`, so uninstall it.
- The fake "Internal CDROM" from the Windows driver is hidden from udisks.
