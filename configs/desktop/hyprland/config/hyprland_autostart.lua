local platform = require("platform")

-- through uwsm like every launch; only its own process's first window takes the workspace and float rules
local function autostart_launch(entry)
    local rules = {}
    if entry.workspace then
        rules.workspace = tostring(entry.workspace) .. " silent"
    end
    if entry.float then
        rules.float = true
        rules.center = true
    end
    hl.exec_cmd("uwsm-app -- " .. entry.cmd, next(rules) and rules or nil)
end

-- Entries waiting on their after window live in a runtime file: plugins.nu's login reload drops start-time handlers.
local function pending_path()
    local runtime, instance = os.getenv("XDG_RUNTIME_DIR"), os.getenv("HYPRLAND_INSTANCE_SIGNATURE")
    if not runtime or not instance then
        return nil
    end
    return runtime .. "/hypr/" .. instance .. "/autostart-pending"
end

local function pending_read()
    local path, out = pending_path(), {}
    local f = path and io.open(path, "r")
    if not f then
        return out
    end

    for line in f:lines() do
        local i = tonumber(line)
        if i and platform.autostart[i] then
            table.insert(out, i)
        end
    end

    f:close()
    return out
end

local function pending_write(indexes)
    local path = pending_path()
    if not path then
        return
    end

    if #indexes == 0 then
        os.remove(path)
        return
    end

    local f = io.open(path, "w")
    if f then
        f:write(table.concat(indexes, "\n"), "\n")
        f:close()
    end
end

-- an after entry waits for a window of that class, fixing a shared workspace's order; one mapped before a reload counts
local function pending_watch()
    local waiting = pending_read()
    if #waiting == 0 then
        return
    end

    -- read again each time: should a reload keep the old state, a second subscription finds the entry gone
    local function release(class)
        local kept = {}
        for _, i in ipairs(pending_read()) do
            if platform.autostart[i].after == class then
                autostart_launch(platform.autostart[i])
            else
                table.insert(kept, i)
            end
        end
        waiting = kept
        pending_write(waiting)
    end

    for _, window in ipairs(hl.get_windows()) do
        release(window.class)
    end

    if #waiting == 0 then
        return
    end

    local subscription
    subscription = hl.on("window.open", function(window)
        release(window.class)
        if #waiting == 0 and subscription then
            subscription:remove()
        end
    end)
end

local function autostart()
    local waiting = {}
    for i, entry in ipairs(platform.autostart) do
        if entry.after then
            table.insert(waiting, i)
        else
            autostart_launch(entry)
        end
    end
    pending_write(waiting)
    pending_watch()
end

-- a reload after start (plugins.nu at login) resumes what still waits
pending_watch()

hl.on("hyprland.start", function()
    -- the hl.env scales too, so quickshell.service and every app it launches see what the compositor's children see
    hl.exec_cmd("uwsm finalize GDK_SCALE")

    -- quickshell's unit waits for the finalize above
    hl.exec_cmd("systemctl --user start quickshell.service")

    -- Qt image copies offer image/jxr, whose encoder segfaults; -f must match every offered type, hence the prefixes
    hl.exec_cmd(
        "uwsm-app -s b -- wl-clip-persist --clipboard regular -f '^((text|application|chromium|x-special)/.*|[^/]*|image/(png|jpeg|gif|webp|bmp|tiff|avif|svg\\+xml))$'"
    )

    -- the shell expands $DOTFILES: an unset getenv would abort this hook
    if platform.cursor.shake then
        hl.exec_cmd("uwsm-app -s b -- $DOTFILES/configs/desktop/hyprland/scripts/plugins.nu")
    end

    -- desktop/shimoji's mascots, only while that module is enabled: its package stays when the module is turned off
    if platform.mascots then
        hl.exec_cmd("uwsm-app -s b -- $DOTFILES/configs/desktop/shimoji/scripts/packs.nu")
    end

    -- monitors a crash or power loss left dimmed keep the low level in their own firmware
    hl.exec_cmd("~/.config/hypr/screen-dim.nu restore")
    -- the screen_shader option's shader, when set
    hl.exec_cmd("$DOTFILES/scripts/toggles/toggle-shader.nu reapply")
    -- a session started docked with the lid already closed
    hl.exec_cmd("$DOTFILES/configs/desktop/hyprland/scripts/lid.nu")

    -- root GUI apps under Xwayland (gparted through pkexec) need the display
    hl.exec_cmd("xhost +SI:localuser:root")
    -- x apps (nsxiv, tk, athena) read their colours only from X resources, empty each session; the files are theme
    -- outputs of desktop/nsxiv and desktop/tk
    hl.exec_cmd(
        'for f in "${XDG_CACHE_HOME:-$HOME/.cache}"/wal/colors-*.Xresources; do [ -f "$f" ] && xrdb -nocpp -merge "$f"; done'
    )

    autostart()

    -- in the monitors' own firmware: a monitor reset or a new one would undo it
    if platform.monitor_speaker_volume then
        -- the shared ddc lock: ddcutil's own i2c flock does not wait, and a bus lost to the bar drops the monitor
        hl.exec_cmd(
            [[flock "$XDG_RUNTIME_DIR/ddc-i2c.lock" sh -c 'for d in $(ddcutil detect --terse 2>/dev/null | sed -n "s/^Display \([0-9]*\)$/\1/p"); do ddcutil --display "$d" setvcp 62 "$0"; done' ]]
                .. platform.monitor_speaker_volume
        )
    end
    if platform.kbd_backlight then
        -- boot only restores the last level (kbd-backlight.conf); the session sets off on battery, else lit
        hl.exec_cmd(
            "grep -qsx Discharging /sys/class/power_supply/BAT*/status && level=0 || level=2; brightnessctl --device="
                .. platform.kbd_backlight
                .. " set $level"
        )
    end
end)
