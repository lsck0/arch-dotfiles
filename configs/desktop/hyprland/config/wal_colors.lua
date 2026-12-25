local FALLBACK = "rgb(2a2a2a)"

local function read_colors()
    local cache = os.getenv("XDG_CACHE_HOME") or (os.getenv("HOME") .. "/.cache")
    local f = io.open(cache .. "/wal/colors", "r")
    if not f then
        return nil
    end

    local colors, i = {}, 0
    for line in f:lines() do
        local hex = line:match("^#(%x%x%x%x%x%x)")
        if hex then
            colors["color" .. i] = "rgb(" .. hex .. ")"
            i = i + 1
        end
    end
    f:close()

    return i > 0 and colors or nil
end

local M = read_colors() or {}
assert(next(M) == nil or M.color0, "wal_colors: the slots do not start at color0")
assert(FALLBACK:match("^rgb%(%x%x%x%x%x%x%)$"), "wal_colors: " .. FALLBACK .. " is no colour hyprland_windows can fade")

return setmetatable(M, {
    __index = function()
        return FALLBACK
    end,
})
