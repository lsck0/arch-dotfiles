local platform = require("platform")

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
