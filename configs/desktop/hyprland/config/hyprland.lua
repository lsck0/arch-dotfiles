local MODULES = {
    "hyprland_autostart",
    "hyprland_input",
    "hyprland_keybindings",
    "hyprland_layout",
    "hyprland_monitors",
    "hyprland_windowrules",
    "hyprland_windows",
    -- last, overrides the rest
    "hyprland_powersave",
}

-- other modules' $XDG_CONFIG_HOME/hypr/dropins/<name>.lua, loaded after the rest and before the power-save overrides
local function dropins()
    local config_home = os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")
    local ok, pipe = pcall(io.popen, "ls '" .. config_home .. "/hypr/dropins' 2>/dev/null")
    if not ok or not pipe then
        return {}
    end
    local names = {}
    for file in pipe:lines() do
        local name = file:match("^([%w_]+)%.lua$")
        if name then
            table.insert(names, "dropins." .. name)
        end
    end
    pipe:close()
    table.sort(names)
    return names
end

local names = dropins()
for i, name in ipairs(names) do
    assert(i == 1 or names[i - 1] < name, "hyprland.lua: " .. name .. " loads twice or out of order")
    table.insert(MODULES, #MODULES, name)
end
assert(MODULES[#MODULES] == "hyprland_powersave", "hyprland.lua: a dropin loads after the power-save overrides")

local function optional(module)
    assert(module:match("^[%w_.]+$"), "hyprland.lua: no module is named " .. module)
    local ok, err = pcall(require, module)
    if not ok then
        io.stderr:write("hyprland config: skipping " .. module .. ": " .. tostring(err) .. "\n")
    end
end

-- package.loaded survives a config reload, so drop everything before requiring
for _, module in ipairs({ "platform", "wal_colors", "style" }) do
    assert(
        not module:match("^hyprland_"),
        "hyprland.lua: " .. module .. " is a value the modules read, not one of them"
    )
    package.loaded[module] = nil
end

for _, module in ipairs(MODULES) do
    package.loaded[module] = nil
end

for _, module in ipairs(MODULES) do
    optional(module)
end

hl.config({ ecosystem = { no_update_news = true } })
