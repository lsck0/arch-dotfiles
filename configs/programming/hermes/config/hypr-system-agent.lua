-- programming/hermes' system agent: a dropdown on its own special workspace, attached to its tmux session
local mod = "SUPER"

-- a GTK application id needs a dot: ghostty ignores --class=system-agent and opens a plain tiled window
local terminal =
    "ghostty --gtk-single-instance=false --class=dev.lsck0.system-agent -e tmux -L system-agent attach -t agent"

hl.window_rule({
    match = { class = "^dev\\.lsck0\\.system-agent$" },
    -- not silent: the window opening there shows the workspace, so the first press opens it in view
    workspace = "special:agent",
    float = true,
    center = true,
    size = "monitor_w*0.6 monitor_h*0.7",
})

-- code:49 is the key under Esc on every layout: the grave keysym is ^ on a German one and never fires
-- hiding closes the window (tmux only detaches): a hidden one regains focus when a quickshell panel closes
hl.bind(mod .. " + code:49", function()
    local window = hl.get_windows({ class = "dev.lsck0.system-agent" })[1]

    -- no toggle here: the empty special workspace it showed closed at once, and the window then opened hidden
    if window == nil then
        hl.exec_cmd("uwsm app -- " .. terminal)
        return
    end

    local shown = hl.get_active_special_workspace()

    if shown == nil or shown.name:gsub("^special:", "") ~= "agent" then
        hl.dispatch(hl.dsp.workspace.toggle_special("agent"))
        return
    end

    -- focused first, so the close cannot hit another window
    hl.dispatch(hl.dsp.focus({ window = "address:" .. window.address }))

    hl.dispatch(hl.dsp.window.close())
end, { description = "system agent: show or hide its window" })

-- ctrl+space is its record key: sent to the pane it works with the window hidden; it answers aloud
hl.bind(
    mod .. " + ALT + a",
    hl.dsp.exec_cmd("tmux -L system-agent send-keys -t agent C-Space"),
    { description = "system agent: talk (start or stop recording)" }
)
