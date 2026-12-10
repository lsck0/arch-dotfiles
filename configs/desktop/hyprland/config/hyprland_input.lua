local platform = require("platform")

hl.config({
    input = {
        kb_layout = platform.keyboard.layout,
        kb_variant = platform.keyboard.variant,
        kb_options = platform.keyboard.options,
        repeat_rate = platform.input.repeat_rate,
        repeat_delay = platform.input.repeat_delay,
        numlock_by_default = platform.input.numlock,
        follow_mouse = platform.pointer.follow_mouse,
        -- on, a new tile's reflow under a resting cursor plus touchpad jitter steals the fresh window's focus
        mouse_refocus = false,
        sensitivity = platform.pointer.sensitivity,
        accel_profile = platform.pointer.accel_profile,
        left_handed = platform.pointer.left_handed,
        touchpad = {
            natural_scroll = platform.pointer.natural_scroll,
            disable_while_typing = true,
            tap_to_click = platform.input.tap_to_click,
            drag_lock = true,
            scroll_factor = platform.input.scroll_factor,
        },
        tablet = {
            -- set globally: the compositor's "-1" suffix on the two pen interfaces is unstable (desktop/tablet)
            output = platform.main_monitor,
        },
    },
})

hl.env("HYPRCURSOR_SIZE", tostring(platform.cursor.size))
hl.env("HYPRCURSOR_THEME", "rose-pine-hyprcursor")
hl.env("XCURSOR_SIZE", tostring(platform.cursor.size))
hl.env("XCURSOR_THEME", "BreezeX-RosePine-Linux")

-- RETEST(hyprland 0.57.2): hw cursors asserted in beginSimple under shape churn; software ones block direct scanout
hl.config({ cursor = { no_hardware_cursors = 1, inactive_timeout = platform.input.cursor_hide_s } })

-- the plugin loads after the config (plugins.nu): until then its keys are unknown
if hl.plugin.dynamic_cursors ~= nil then
    hl.config({
        plugin = {
            dynamic_cursors = {
                enabled = true,
                mode = "none",
                shake = {
                    enabled = platform.cursor.shake,
                    threshold = 4,
                    base = 4.0,
                    speed = 4.0,
                    limit = 0.0, -- no ceiling
                    timeout = 500,
                    -- no-op while mode is "none", explicit for a later mode switch
                    effects = true,
                },
                hyprcursor = { enabled = true, nearest = true, resolution = -1, fallback = "clientside" },
            },
        },
    })
end
