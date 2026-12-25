local platform = require("platform")
local style = require("style")

-- steam drops its toasts on whatever monitor it thinks is primary
hl.window_rule({ match = { title = "^notificationtoasts" }, float = true, monitor = platform.main_monitor })

-- window_opacity, opaque by default, for windows that are chrome and text only: their toolkits declare them opaque, so
-- Hyprland blurs nothing behind them and a fade shows the wallpaper and windows behind sharp through their text; the
-- glass stays with what draws its own translucent background (terminals, the shell); whatever shows documents, images,
-- video or a canvas (okular, krita, inkscape, mpv, browsers) is never listed, since opacity takes its content too
if style.opacity_window < 1 then
    for _, class in ipairs({
        "^[Ss]potify$",
        "^feishin$",
        "^discord$",
        "^app.fluxer.FluxerDesktop$",
        "^org.telegram.desktop$",
        "^nemo$",
        "^(org.kde.)?dolphin$",
        -- text editors, as neovide and the terminal editors
        "^Emacs$",
        "^org.gnome.TextEditor$",
        -- kde utilities
        "^org.kde.(ark|bluedevilwizard|bluedevilsendfile|kleopatra|kdeconnect.app|kdeconnect.sms|knetattach)$",
        "^org.kde.(kwatchgnupg|plasma.printqueue|plasma.emojier)$",
        "^kdesystemsettings$",
        -- gnome and gtk utilities
        "^org.gnome.(Calculator|Calendar)$",
        "^org.gnome.design.Contrast$",
        "^io.missioncenter.MissionCenter$",
        "^it.mijorus.gearlever$",
        "^io.gitlab.metadatacleaner.metadatacleaner$",
        "^org.bleachbit.BleachBit$",
        "^(nwg-look|system-config-printer|filezilla|font-manager)$",
        -- audio and system tools
        "^org.pulseaudio.pavucontrol$",
        "^org.rncbc.qpwgraph$",
        "^(qdbusviewer|alsoft-config)$",
    }) do
        hl.window_rule({ match = { class = class }, opacity = style.opacity_window })
    end
    hl.window_rule({ match = { initial_title = "^Discord Popout$" }, opacity = 1 })
end

-- a link opened from another app follows to the browser; misc.focus_on_activate stays off so no other window asks
hl.window_rule({ match = { class = "^(firefox|chromium)$" }, focus_on_activate = true })

-- awakened poe trade: a pinned overlay above the game
hl.window_rule({
    match = { class = "^awakened-poe-trade$" },
    float = true,
    pin = true,
    border_size = 0,
    no_shadow = true,
    no_anim = true,
    opacity = 1,
})

-- every window of the gtk portal is a dialog (file chooser, app chooser, access prompt), whatever its language
hl.window_rule({ match = { class = "^xdg-desktop-portal-gtk$" }, float = true, center = true })

-- firefox, chromium and firefox in German
hl.window_rule({
    match = { title = "^(Picture[- ]in[- ][Pp]icture|Bild-im-Bild)$" },
    float = true,
    pin = true,
    keep_aspect_ratio = true,
})

hl.window_rule({ match = { class = "^notes-scratch$" }, float = true, center = true, size = "900 600" })

hl.window_rule({ match = { class = "^omarchy-share-picker$" }, float = true, center = true, size = "1150 750" })

-- boomer's first frame maps where a new float does, a shifted flash: it maps hidden, moves to top-left, then shows
local BOOMER_SHOW_MS = 60

hl.window_rule({ match = { title = "^wayland-boomer$" }, float = true, no_anim = true, opacity = 0 })

hl.on("window.open", function(window)
    if window.title ~= "wayland-boomer" then
        return
    end

    local x, y
    for _, monitor in ipairs(hl.get_monitors()) do
        if not monitor.name:match("^HEADLESS%-") then
            x = math.min(x or monitor.position.x, monitor.position.x)
            y = math.min(y or monitor.position.y, monitor.position.y)
        end
    end

    local target = "address:" .. window.address
    hl.dispatch(hl.dsp.window.move({ x = x, y = y, window = target }))

    hl.timer(function()
        hl.dispatch(hl.dsp.window.set_prop({ window = target, prop = "opacity", value = 1 }))
    end, { timeout = BOOMER_SHOW_MS, type = "oneshot" })
end)

local UTILITY_SIZE = "min(1080,monitor_w*0.8) min(720,monitor_h*0.8)"

for _, class in ipairs({
    "^nemo$",
    "^(org.kde.)?dolphin$",
    "^io.missioncenter.MissionCenter$",
    "^org.pulseaudio.pavucontrol$",
}) do
    hl.window_rule({ match = { class = class }, float = true, center = true, size = UTILITY_SIZE })
end

-- an xwayland dialog with no parent: maps at the global origin, which is another output's corner when scaled
hl.window_rule({ match = { class = "^Hexchat$", title = "^Network List - HexChat$" }, center = true })

for _, match in ipairs({ { class = "^steam$" }, { title = "^gnyame$" }, { class = "^[Ww]aydroid.*$" } }) do
    hl.window_rule({ match = match, float = true })
end

-- steam's main window tiles, its dialogs float
hl.window_rule({ match = { title = "^Steam$" }, float = false })
-- steam menus are untitled windows far larger than the menu: border, shadow and blur make a dark slab
hl.window_rule({
    match = { class = "^steam$", title = "^$" },
    no_blur = true,
    no_shadow = true,
    border_size = 0,
    no_anim = true,
})

local DIABLO_SIZE = "monitor_h*1.0667 monitor_h*0.8"
hl.window_rule({
    match = { class = "^gamescope$", title = "^Diablo II$" },
    float = true,
    center = true,
    size = DIABLO_SIZE,
})

-- unreal's slate child windows (menus, drag previews) tile tiny and mispositioned
hl.window_rule({ match = { class = "^UnrealEditor$" }, float = true })

-- floating, they map before the output scale is known and render scaled up and clipped
hl.window_rule({
    match = { class = "^UnrealEditor$", title = "^(.* - Unreal Editor|Unreal Engine [0-9.]+)$" },
    float = false,
})

-- the message log it opens after a load with warnings maps at 60x30 under the float rule above; give it a real size
hl.window_rule({ match = { class = "^UnrealEditor$", title = "^Message Log$" }, size = "1200 700", center = true })

-- unanimated: grim captures right after slurp's overlay exits, a fade-out would still show the region border
hl.layer_rule({ name = "slurp-no-anim", match = { namespace = "^selection$" }, no_anim = true })
-- the shell animates its own surfaces; a compositor slide or fade on top would play every open twice
hl.layer_rule({ name = "quickshell-no-anim", match = { namespace = "^quickshell-" }, no_anim = true })

hl.layer_rule({
    name = "quickshell-blur",
    match = {
        namespace = "^quickshell-(bar|panel-.+|osd|notifications|alert|appsearch|clipboard|powermenu|overview|image-picker"
            .. "|reminders|wifiqr|speedtest|settings|tasks|desktop-widgets|polkit|scrim)$",
    },
    blur = true,
    blur_popups = true,
    ignore_alpha = 0.3,
    -- the cached wallpaper blur whatever is behind: one glass, the backdrop the opacities are computed for
    xray = true,
})

-- the scrim lies under the card; no glow halos, so a low ignore_alpha blurs its whole fade, not from halfway
hl.layer_rule({
    name = "quickshell-scrim",
    match = { namespace = "^quickshell-scrim$" },
    -- blur_menus off: the screen behind an open card is only dimmed, the card keeps its own glass
    blur = platform.look.blur_menus,
    xray = false,
    order = 1,
    ignore_alpha = 0.02,
})

-- X11 menus and tooltips are untitled floating windows: blur off for them leaves the window under a menu as it is
if not platform.look.blur_menus then
    hl.window_rule({ match = { xwayland = true, float = true, title = "^$" }, no_blur = true })
end

-- blur off with blur_menus on: every window but those X11 menus loses its blur, the shell's layers keep theirs
if not platform.look.blur and platform.look.blur_menus then
    hl.window_rule({ match = { xwayland = false }, no_blur = true })
    hl.window_rule({ match = { xwayland = true, float = false }, no_blur = true })
    hl.window_rule({ match = { xwayland = true, title = "^.+$" }, no_blur = true })
end
