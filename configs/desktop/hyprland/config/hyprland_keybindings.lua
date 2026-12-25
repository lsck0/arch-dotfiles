local platform = require("platform")

-- mod.nu writes both, so a missing one is a renamed one, which would only drop its keys
assert(type(platform.apps) == "table", "keybindings: platform.lua names no default apps")
assert(type(platform.mascots) == "boolean", "keybindings: platform.lua says nothing about the mascots")

local mod = "SUPER"
-- workspaces 1 to 10 on keys 1 to 0, the WORKSPACE_COUNT that mod.nu splits over the outputs
local WORKSPACE_COUNT = 10

local function shell_bin(name)
    assert(name:match("^[%l-]+$"), "keybindings: no command of ~/.local/bin is named " .. name)
    return "~/.local/bin/" .. name
end

local function hypr_script(name)
    assert(name:match("^[%l-]+%.nu$"), "keybindings: no script of desktop/hyprland is named " .. name)
    return "$DOTFILES/configs/desktop/hyprland/scripts/" .. name
end

local function quickshell_cmd(target, fn)
    assert(target:match("^%l+$"), "keybindings: no ipc target is named " .. target)
    assert(fn:match("^%a+"), "keybindings: " .. target .. " is called without a function")
    return "quickshell ipc -p ~/.config/quickshell call " .. target .. " " .. fn
end

local function quickshell_call(target, fn)
    return hl.dsp.exec_cmd(quickshell_cmd(target, fn))
end

local function quickshell_toggle(target)
    return quickshell_call(target, "toggle")
end

-- An app gets its own scope in app.slice: out of the compositor's protected cgroup, an oomd candidate on its own.
local function app(cmd)
    assert(not cmd:match("^uwsm"), "keybindings: two scopes for " .. cmd)
    return hl.dsp.exec_cmd("uwsm-app -- " .. cmd)
end

-- base/xdg's first default app of a kind, by desktop entry; none set, false: no bind
local function default_app(keys, entry, kind)
    assert(keys:match("^ %+ %l$"), "keybindings: the " .. kind .. "'s key is written ' + <letter>', not " .. keys)
    assert(entry == nil or entry.name ~= "", "keybindings: the " .. kind .. " shows no name in the keybind list")
    return entry and { mod .. keys, app(entry.desktop), kind .. " (" .. entry.name .. ")" } or false
end

local function helper(cmd)
    assert(not cmd:match("^%-"), "keybindings: uwsm-app would take " .. cmd .. " as its own flag")
    return hl.dsp.exec_cmd("uwsm-app -s b -- " .. cmd)
end

local function media_key(action)
    assert(action:match("^%l[%l-]*%l$"), "keybindings: no media action is named " .. action)
    return hl.dsp.exec_cmd(shell_bin("qs-media-key") .. " " .. action)
end

local function screenshot(keys, target, what)
    local known = target == "region" or target == "output" or target == "window"
    assert(known, "keybindings: screenshot.nu captures no " .. target)
    local command = hl.dsp.exec_cmd(hypr_script("screenshot.nu") .. " " .. target)
    return { keys, command, "screenshot " .. what .. " to ~/pictures/screenshots and the clipboard" }
end

-- Obs hotkeys only fire while obs is focused on wayland; timeout covers obs closed.
local function obs_command(cmd)
    assert(cmd:match("^%a+$"), "keybindings: " .. cmd .. " would break the json it is put into")
    return hl.dsp.exec_cmd(
        'echo \'{"cmd":"'
            .. cmd
            .. "\"}' | timeout 5 "
            .. "$DOTFILES/configs/desktop/quickshell/config/plugins/bar/widgets/obs-status.nu >/dev/null"
    )
end

-- locked keys work on the lock screen too; repeating ones fire again while held
local LOCKED = { locked = true }
local LOCKED_REPEATING = { locked = true, repeating = true }
local NOTES_DIR = 'd="$HOME/sync/notes"; mkdir -p "$d"; '

assert(not NOTES_DIR:find("'"), "keybindings: a single quote ends the sh -c '' the notes keys put NOTES_DIR in")

-- { keys, dispatcher, description, options }, bound in this order, the order the keybind list shows them
local BINDS = {
    { mod .. " + SHIFT + e", quickshell_toggle("powermenu"), "power menu" },
    screenshot("Print", "region", "a region"),
    screenshot(mod .. " + SHIFT + s", "region", "a region"),
    screenshot("SHIFT + Print", "output", "the focused monitor"),
    screenshot(mod .. " + Print", "window", "the active window"),
    {
        mod .. " + ALT + Print",
        hl.dsp.exec_cmd(hypr_script("record.nu")),
        "start or stop a screen recording into ~/videos/recordings",
    },
    platform.mascots and { mod .. " + SHIFT + y", hl.dsp.exec_cmd("shimejictl stop"), "stop the desktop mascots" }
        or false,
    { mod .. " + F9", obs_command("saveReplay"), "obs: save the replay buffer" },
    { mod .. " + SHIFT + F9", obs_command("toggleReplay"), "obs: start or stop the replay buffer" },
    -- mangohud's own toggle_hud never sees a key on wayland (gaming/mangohud); non-consuming so editors keep shift+f12
    {
        "SHIFT + F12",
        hl.dsp.exec_cmd(shell_bin("mangohud-toggle")),
        "show or hide the mangohud overlay",
        { non_consuming = true },
    },
    -- teamspeak's push-to-talk helper reads X11 keys only: it runs under XWayland (socials/apps) and gets F13 passed
    { "F13", hl.dsp.pass({ window = "class:(?i)^teamspeak" }), "teamspeak push-to-talk" },
    { mod .. " + Tab", quickshell_call("overview", "open"), "overview of workspaces and windows" },
    {
        mod .. " + Return",
        hl.dsp.exec_cmd(
            "gdbus call --session --timeout 5 --dest com.mitchellh.ghostty --object-path /com/mitchellh/ghostty"
                .. " --method org.gtk.Actions.Activate new-window '[]' '{}' || uwsm-app -- kitty"
        ),
        "terminal (ghostty, kitty when ghostty is down)",
    },
    { mod .. " + SHIFT + Return", app("kitty"), "kitty terminal" },
    default_app(" + a", platform.apps.browser, "browser"),
    { mod .. " + SHIFT + a", app("qutebrowser"), "qutebrowser" },
    { mod .. " + d", quickshell_toggle("appsearch"), "app launcher" },
    -- F1, not slash: on the de layout / is SHIFT+7, which moves the window to workspace 7
    { mod .. " + F1", quickshell_call("appsearch", "openWith '? '"), "keybind list" },
    { mod .. " + SHIFT + d", quickshell_call("notifications", "dismissAll"), "dismiss every notification on screen" },
    {
        mod .. " + ALT + d",
        hl.dsp.exec_cmd(
            "cmd=$(bash -c 'compgen -c' | sort -u | "
                .. hypr_script("picker.nu")
                .. ' -p run) && uwsm-app -- sh -c "$cmd"'
        ),
        "run a command from $PATH (the launcher while quickshell is down)",
    },
    {
        mod .. " + SHIFT + r",
        hl.dsp.exec_cmd("$DOTFILES/configs/desktop/quickshell/config/restart.nu"),
        "restart quickshell",
    },
    -- loginctl, so hypridle's lock_cmd picks quickshell or hyprlock
    { mod .. " + Escape", hl.dsp.exec_cmd("loginctl lock-session"), "lock the screen" },
    { mod .. " + m", quickshell_call("discord", "toggleMute"), "mute or unmute discord" },
    default_app(" + e", platform.apps.file_manager, "file manager"),
    default_app(" + n", platform.apps.editor, "editor"),
    {
        mod .. " + SHIFT + n",
        app("kitty --class notes-scratch sh -c '" .. NOTES_DIR .. 'exec "${EDITOR:-nvim}" "$d/notes.md"\''),
        "notes pad in a floating editor",
    },
    -- the notes are plain markdown in ~/sync/notes: nvim opens on the capture inbox with the folder as its cwd
    {
        mod .. " + ALT + n",
        app("kitty --class notes sh -c '" .. NOTES_DIR .. 'cd "$d"; exec "${EDITOR:-nvim}" inbox.md\''),
        "notes folder in the editor, on the inbox",
    },
    { mod .. " + i", quickshell_call("appsearch", "openWith '+ '"), "quick capture: task (! reminder, # note)" },
    { mod .. " + SHIFT + i", quickshell_call("appsearch", "openWith '! '"), "quick reminder" },
    { mod .. " + o", quickshell_toggle("tasks"), "tasks and notes panel" },
    { mod .. " + ALT + v", helper(shell_bin("dictate")), "dictation: speak, press again to type it" },
    { mod .. " + comma", quickshell_toggle("settings"), "settings window" },
    { mod .. " + p", hl.dsp.exec_cmd("hyprpicker -a -n"), "pick a screen color to the clipboard" },
    { mod .. " + t", quickshell_call("shell", "summon panel.reminders {}"), "timer and pomodoro" },
    { mod .. " + SHIFT + t", app("missioncenter"), "system monitor (mission center)" },
    { mod .. " + CTRL + w", helper(shell_bin("qs-wallpaper-picker")), "wallpaper picker" },
    { mod .. " + SHIFT + w", helper(shell_bin("qs-wallpaper-picker") .. " --themes"), "theme picker" },
    platform.mascots and { mod .. " + y", helper(shell_bin("spawn-shimeji")), "spawn a desktop mascot" } or false,
    { mod .. " + x", app(hypr_script("boomer.nu")), "magnifier (boomer)" },
    { mod .. " + q", hl.dsp.exec_cmd(hypr_script("window-close.nu")), "close the window (a gamescope game is killed)" },
    { mod .. " + space", hl.dsp.window.float({ action = "toggle" }), "float or tile the window" },
    { mod .. " + s", hl.dsp.focus({ last = true }), "focus the previous window" },
    { mod .. " + f", hl.dsp.window.fullscreen({ mode = "fullscreen", action = "toggle" }), "fullscreen the window" },
    { mod .. " + v", quickshell_toggle("clipboard"), "clipboard history" },
    { mod .. " + u", helper(shell_bin("phone") .. " clipboard --notify"), "clipboard to the phone's clipboard" },
    {
        mod .. " + SHIFT + u",
        helper(shell_bin("phone") .. " share --notify"),
        "share the clipboard's files, link or text with the phone",
    },
    { mod .. " + g", hl.dsp.layout("togglesplit"), "toggle the split direction" },
    { "XF86AudioPlay", media_key("play-pause"), "play or pause media", LOCKED },
    { "XF86AudioMedia", media_key("play-pause"), "play or pause media", LOCKED },
    { "XF86AudioPrev", media_key("previous"), "previous track", LOCKED },
    { "XF86AudioNext", media_key("next"), "next track", LOCKED },
    { "XF86AudioStop", media_key("stop"), "stop media", LOCKED },
    { "XF86AudioRaiseVolume", media_key("volume-up"), "volume up", LOCKED_REPEATING },
    { "XF86AudioLowerVolume", media_key("volume-down"), "volume down", LOCKED_REPEATING },
    { "XF86AudioMute", media_key("volume-mute"), "mute the output", LOCKED },
    { "XF86AudioMicMute", media_key("mic-mute"), "mute the microphone", LOCKED },
    { "XF86MonBrightnessUp", media_key("brightness-up"), "brightness up", LOCKED_REPEATING },
    { "XF86MonBrightnessDown", media_key("brightness-down"), "brightness down", LOCKED_REPEATING },
    {
        "SHIFT + XF86MonBrightnessUp",
        media_key("software-brightness-up"),
        "software brightness up (color grading)",
        LOCKED_REPEATING,
    },
    {
        "SHIFT + XF86MonBrightnessDown",
        media_key("software-brightness-down"),
        "software brightness down (color grading)",
        LOCKED_REPEATING,
    },
    { "XF86KbdBrightnessUp", media_key("kbd-backlight-up"), "keyboard backlight up", LOCKED },
    { "XF86KbdBrightnessDown", media_key("kbd-backlight-down"), "keyboard backlight down", LOCKED },
    { "XF86KbdLightOnOff", media_key("kbd-backlight-toggle"), "keyboard backlight on or off", LOCKED },
    { mod .. " + SHIFT + b", media_key("kbd-backlight-toggle"), "keyboard backlight on or off", LOCKED },
    -- agent-guard inhibits the lid switch on mains; then an undocked close locks instead of suspending
    {
        "switch:on:Lid Switch",
        hl.dsp.exec_cmd(
            hypr_script("lid.nu")
                .. " closed; loginctl show-session -p BlockInhibited --value | grep -qw handle-lid-switch"
                .. " && loginctl show-session -p Docked --value | grep -qx no && loginctl lock-session"
        ),
        "lid closed: internal panel off when docked, lock when inhibited and undocked",
        LOCKED,
    },
    {
        "switch:off:Lid Switch",
        hl.dsp.exec_cmd(hypr_script("lid.nu") .. " open"),
        "lid opened: internal panel back on",
        LOCKED,
    },
}

-- false entries, a default app that is not installed or mascots while desktop/shimeji is off, bind nothing
local function bind_all(binds)
    local bound = {}
    for i, bind in ipairs(binds) do
        if bind then
            assert(type(bind[1]) == "string", "keybindings: entry " .. i .. " has no keys")
            assert(bind[2] ~= nil, "keybindings: " .. bind[1] .. " does nothing")
            assert(bind[3] and bind[3] ~= "", "keybindings: " .. bind[1] .. " is blank in the keybind list")
            assert(not bound[bind[1]], "keybindings: " .. bind[1] .. " is bound twice, both would fire")
            bound[bind[1]] = true
            local options = { description = bind[3] }

            for key, value in pairs(bind[4] or {}) do
                assert(key ~= "description", "keybindings: " .. bind[1] .. " has two descriptions")
                options[key] = value
            end

            hl.bind(bind[1], bind[2], options)
        end
    end
end

bind_all(BINDS)

local DIRECTIONS = {
    { keys = { "h", "Left" }, focus = "left", move = "l", x = -1, y = 0 },
    { keys = { "l", "Right" }, focus = "right", move = "r", x = 1, y = 0 },
    { keys = { "k", "Up" }, focus = "up", move = "u", x = 0, y = -1 },
    { keys = { "j", "Down" }, focus = "down", move = "d", x = 0, y = 1 },
}

hl.config({ binds = { movefocus_cycles_groupfirst = true } })

-- i3 tabs: left/right reorder within the group, then leave it at its edge
local function move_through_tabs(direction)
    assert(direction.move:match("^[lrud]$"), "keybindings: no window moves " .. direction.move)
    local window = hl.get_active_window()
    local group = window and window.group

    if group and group.size > 1 then
        if direction.move == "l" and group.current_index > 1 then
            return hl.dsp.group.move_window({ forward = false })
        elseif direction.move == "r" and group.current_index < group.size then
            return hl.dsp.group.move_window({ forward = true })
        end
    end

    return hl.dsp.window.move({ direction = direction.move, group_aware = true })
end

for _, direction in ipairs(DIRECTIONS) do
    assert(
        direction.focus:sub(1, 1) == direction.move,
        "keybindings: " .. direction.focus .. " moves " .. direction.move
    )
    assert(
        math.abs(direction.x) + math.abs(direction.y) == 1,
        "keybindings: " .. direction.focus .. " resizes two edges"
    )
    for _, key in ipairs(direction.keys) do
        hl.bind(
            mod .. " + " .. key,
            hl.dsp.focus({ direction = direction.focus }),
            { description = "focus the window " .. direction.focus }
        )
        hl.bind(mod .. " + SHIFT + " .. key, function()
            hl.dispatch(move_through_tabs(direction))
        end, {
            description = "move the window "
                .. direction.focus
                .. ((direction.move == "l" or direction.move == "r") and ", reordering its tab first" or ""),
        })
        hl.bind(
            mod .. " + CTRL + " .. key,
            hl.dsp.window.move({ into_or_create_group = direction.move }),
            { description = "tab the window with its neighbour " .. direction.focus }
        )
    end
end

hl.bind(mod .. " + w", hl.dsp.group.toggle(), { description = "tab or untab the window (i3 tabbed)" })
hl.bind(mod .. " + c", hl.dsp.group.next(), { description = "next tab" })
hl.bind(mod .. " + SHIFT + c", hl.dsp.group.prev(), { description = "previous tab" })

assert(WORKSPACE_COUNT <= 10, "keybindings: " .. WORKSPACE_COUNT .. " workspaces on ten number keys")
for workspace = 1, WORKSPACE_COUNT do
    local key = tostring(workspace % 10)
    hl.bind(
        mod .. " + " .. key,
        hl.dsp.focus({ workspace = workspace }),
        { description = "focus workspace " .. workspace }
    )
    hl.bind(
        mod .. " + SHIFT + " .. key,
        hl.dsp.window.move({ workspace = workspace }),
        { description = "move the window to workspace " .. workspace }
    )
end

hl.bind(mod .. " + mouse:272", hl.dsp.window.drag(), { mouse = true, description = "move the window with the mouse" })
hl.bind(
    mod .. " + mouse:273",
    hl.dsp.window.resize(),
    { mouse = true, description = "resize the window with the mouse" }
)

local RESIZE_STEP = 30

hl.bind(mod .. " + r", hl.dsp.submap("resize"), { description = "resize mode" })
hl.define_submap("resize", function()
    for _, direction in ipairs(DIRECTIONS) do
        for _, key in ipairs(direction.keys) do
            hl.bind(
                key,
                hl.dsp.window.resize({ x = direction.x * RESIZE_STEP, y = direction.y * RESIZE_STEP, relative = true }),
                { repeating = true, description = "resize the window by " .. RESIZE_STEP .. " px" }
            )
        end
    end

    hl.bind(mod .. " + r", hl.dsp.submap("reset"), { description = "leave resize mode" })
    hl.bind("Escape", hl.dsp.submap("reset"), { description = "leave resize mode" })
    hl.bind("catchall", hl.dsp.submap("reset"), { description = "leave resize mode" })
end)

local PANELS = {
    { key = "a", panel = "audio-io", name = "audio" },
    { key = "b", panel = "notifications", name = "notifications" },
    { key = "c", panel = "clock", name = "clock and calendar" },
    { key = "d", panel = "display", name = "display" },
    { key = "h", panel = "homelab", name = "homelab" },
    { key = "i", panel = "agents", name = "agents" },
    { key = "m", panel = "media", name = "media" },
    { key = "n", panel = "network", name = "network" },
    { key = "o", panel = "obs", name = "obs" },
    { key = "s", panel = "system", name = "system" },
    { key = "v", panel = "discord", name = "discord voice" },
    { key = "w", panel = "weather", name = "weather" },
}

hl.bind(mod .. " + b", hl.dsp.submap("panels"), { description = "bar panel: then a letter (a n s c ...)" })
hl.define_submap("panels", "reset", function()
    local taken = {}
    for _, entry in ipairs(PANELS) do
        assert(entry.key:match("^%l$"), "keybindings: " .. entry.panel .. " opens on one letter, not " .. entry.key)
        assert(entry.panel:match("^[%l-]+$"), "keybindings: no panel is named " .. entry.panel)
        assert(not taken[entry.key], "keybindings: two panels on " .. entry.key)
        taken[entry.key] = true
        for _, keys in ipairs({ entry.key, mod .. " + " .. entry.key }) do
            hl.bind(
                keys,
                quickshell_call("bar", "toggle " .. entry.panel),
                { description = "bar panel: " .. entry.name }
            )
        end
    end
    hl.bind("catchall", hl.dsp.submap("reset"), { description = "leave the panel keys" })
end)

hl.define_submap("overview", function()
    hl.bind(mod .. " + Tab", quickshell_call("overview", "next"), { repeating = true, description = "next workspace" })
    hl.bind(
        mod .. " + SHIFT + Tab",
        quickshell_call("overview", "prev"),
        { repeating = true, description = "previous workspace" }
    )
    hl.bind(mod .. " + Return", quickshell_call("overview", "commit"), { description = "go to the selected workspace" })
    hl.bind(
        "Escape",
        hl.dsp.exec_cmd(quickshell_cmd("overview", "close") .. "; hyprctl dispatch 'hl.dsp.submap(\"reset\")'"),
        { description = "close the overview" }
    )
end)
