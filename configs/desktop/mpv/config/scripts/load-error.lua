-- A file mpv cannot open (an AppArmor denial, a missing file) ends with no window: say so in a notification.
local path

mp.register_event("start-file", function()
    path = mp.get_property("path")
end)

mp.register_event("end-file", function(event)
    if event.reason ~= "error" then
        return
    end
    mp.command_native({
        name = "subprocess",
        playback_only = false,
        args = {
            "notify-send",
            "--app-name=mpv",
            "--urgency=critical",
            "mpv could not play",
            (path or "?") .. ": " .. (event.file_error or "unknown error"),
        },
    })
end)
