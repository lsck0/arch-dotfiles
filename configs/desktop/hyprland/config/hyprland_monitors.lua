local platform = require("platform")

-- no Xft.dpi: gtk under GDK_SCALE would scale its fonts twice
hl.env("GDK_SCALE", platform.xwayland_scale)

hl.config({ xwayland = { force_zero_scaling = true } })

for _, monitor in ipairs(platform.monitors) do
    hl.monitor(monitor)
end

hl.monitor({ output = "", mode = "preferred", position = "auto", scale = "auto" })

-- an unplugged projector must not leave a notebook whose panel is off without a picture
hl.on("monitor.removed", function()
    hl.exec_cmd("$DOTFILES/configs/desktop/hyprland/scripts/lid.nu unplugged")
end)

hl.config({
    misc = {
        allow_session_lock_restore = true,
        animate_manual_resizes = false,
        disable_hyprland_logo = true,
        disable_splash_rendering = true,
        focus_on_activate = false,
        force_default_wallpaper = 0,
        key_press_enables_dpms = true,
        mouse_move_enables_dpms = true,
        vrr = platform.vrr,
    },
    render = {
        -- 2 not 1: a maximized app (unreal editor) flickers flipping scanout against its child windows
        direct_scanout = 2,
        -- fullscreen mpv switched the monitor to hdr: reset and bad colours
        cm_auto_hdr = 0,
    },
})
