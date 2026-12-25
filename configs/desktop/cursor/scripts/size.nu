# The pointer size, apart from the module: desktop/hyprland reads it, and cursor's mod.nu imports hyprland's.

use std/assert

# size_px's default, for a reader whose platform leaves this module out
export const CURSOR_SIZE_PX = 30

# The size a reader's cfg.deps entry for this module names.
export def cursor-size [cursor: any]: nothing -> int {
    let size = $cursor.size_px? | default $CURSOR_SIZE_PX
    # a renamed option would fall back to the default without a word
    assert ($cursor == null or "size_px" in $cursor) $"cursor-size: desktop/cursor has no size_px: ($cursor | columns)"
    assert ($size > 0) $"cursor-size: a pointer of ($size) px"
    $size
}
