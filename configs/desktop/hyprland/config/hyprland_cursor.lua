local platform = require("platform")

hl.env("HYPRCURSOR_SIZE", tostring(platform.cursor.size))
hl.env("HYPRCURSOR_THEME", "rose-pine-hyprcursor")
hl.env("XCURSOR_SIZE", tostring(platform.cursor.size))
hl.env("XCURSOR_THEME", "BreezeX-RosePine-Linux")

-- RETEST(hyprland 0.57.2): hw cursors asserted in beginSimple under shape churn; software ones block direct scanout
hl.config({ cursor = { no_hardware_cursors = 1, inactive_timeout = platform.input.cursor_hide_s } })
