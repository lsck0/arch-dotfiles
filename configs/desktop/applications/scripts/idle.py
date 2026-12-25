#!/usr/bin/python3
# IDLE converts tk's pixel fonts to points once tk scaling passes HiDPI, so raising the scaling scales all of its ui.
import idlelib.util
import os
from idlelib.pyshell import main

fix_scaling = idlelib.util.fix_scaling


def fix_scaling_xwayland(root):
    assert fix_scaling is not fix_scaling_xwayland, (
        "fix_scaling was saved after its replacement: this would call itself"
    )
    scale = float(os.environ.get("GDK_SCALE", "1"))
    unscaled = float(root.tk.call("tk", "scaling"))
    assert unscaled > 0, f"tk scaling {unscaled} gives every font size 0"
    root.tk.call("tk", "scaling", unscaled * scale)
    fix_scaling(root)


idlelib.util.fix_scaling = fix_scaling_xwayland

if __name__ == "__main__":
    main()
