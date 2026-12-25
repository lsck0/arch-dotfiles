local platform = require("platform")
local wal = require("wal_colors")
local style = require("style")

local function faded(color)
    assert(color:match("^rgb%(%x%x%x%x%x%x%)$"), "windows: " .. color .. " would stay opaque")
    return (color:gsub("rgb%((%x+)%)", "rgba(%1aa)"))
end
assert(type(platform.look.blur_menus) == "boolean", "windows: platform.lua says nothing about blurred menus")

-- the shell's focus colours from style.lua, wal's slots before the first theme writes it: the focused window in accent
-- to accent2, a locked group in accent2 alone, so a locked group reads apart from an open one
local accent = style.accent or wal.color4
local accent2 = style.accent2 or wal.color5
local active_border = { colors = { accent, accent2 }, angle = 45 }
local inactive_border = faded(wal.color8)

-- the shell's motion (quickshell Commons/Style.qml) in deciseconds; windows travel farther than a panel and take slow
hl.curve("enter", { type = "bezier", points = { { 0.05, 0.7 }, { 0.1, 1 } } })
hl.curve("exit", { type = "bezier", points = { { 0.3, 0 }, { 0.8, 0.15 } } })

local ANIMATIONS = {
    { leaf = "global", speed = 2.4, bezier = "enter" },
    { leaf = "windowsIn", speed = 2.4, bezier = "enter", style = "popin 90%" },
    { leaf = "windowsOut", speed = 1.2, bezier = "exit", style = "popin 95%" },
    { leaf = "windowsMove", speed = 2.4, bezier = "enter" },
    { leaf = "border", speed = 0.9, bezier = "enter" },
    { leaf = "fade", speed = 1.6, bezier = "enter" },
    { leaf = "fadeOut", speed = 1.2, bezier = "exit" },
    { leaf = "fadeLayersOut", speed = 1.2, bezier = "exit" },
    { leaf = "fadePopupsOut", speed = 1.2, bezier = "exit" },
    { leaf = "layers", speed = 1.6, bezier = "enter", style = "fade" },
    { leaf = "layersOut", speed = 1.2, bezier = "exit" },
    { leaf = "workspaces", speed = 2.4, bezier = "enter", style = "slidefade 15%" },
    { leaf = "specialWorkspace", speed = 2.4, bezier = "enter", style = "slidefadevert 15%" },
    { leaf = "zoomFactor", speed = 1.6, bezier = "enter" },
}

for _, animation in ipairs(ANIMATIONS) do
    animation.enabled = true
    hl.animation(animation)
end

hl.config({ animations = { enabled = platform.look.animations } })

hl.config({
    general = {
        gaps_in = platform.look.gaps_in,
        gaps_out = platform.look.gaps_out,
        border_size = style.border,
        col = {
            active_border = active_border,
            inactive_border = inactive_border,
        },
        layout = "dwindle",
    },
    decoration = {
        rounding = style.rounding,
        blur = {
            -- blur off with blur_menus on keeps it for shell, popups and menus, off per window in windowrules
            enabled = platform.look.blur or platform.look.blur_menus,
            size = 6,
            passes = 3,
            popups = platform.look.blur_menus,
            contrast = 1.0,
            brightness = style.blur_brightness or 1.0,
            noise = 0.02,
            vibrancy = 0.3,
            vibrancy_darkness = 1.0,
        },
        shadow = {
            enabled = platform.look.shadows,
            range = 14,
            render_power = 3,
            color = "rgba(00000077)",
            color_inactive = "rgba(00000030)",
        },
    },
    group = {
        col = {
            border_active = active_border,
            border_inactive = inactive_border,
            border_locked_active = accent2,
            border_locked_inactive = faded(accent2),
        },
        groupbar = {
            font_family = style.font,
            font_size = style.font_size,
            font_weight_active = "normal",
            font_weight_inactive = "normal",
            height = style.font_size + 8,
            gradients = true,
            rounding = style.rounding,
            gradient_rounding = style.rounding,
            indicator_height = 0,
            gaps_in = 1,
            gaps_out = 0,
            keep_upper_gap = false,
            text_color = style.tab_active_text or wal.color15,
            text_color_inactive = style.bar_text or wal.color15,
            col = {
                active = style.tab_active_bg or wal.color8,
                inactive = style.bar_bg or wal.color0,
                locked_active = style.tab_active_bg or wal.color8,
                locked_inactive = style.bar_bg or wal.color0,
            },
        },
    },
})
