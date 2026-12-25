-- nvim.test.nu's --cmd hook: records every WARN and ERROR notification, through whichever vim.notify a plugin installs,
-- and the last colorscheme loaded, since not every one sets g:colors_name (night-owl)
_G.dot_test = { notes = {}, very_lazy = false, colorscheme = nil }

local function notify_wrap(notify)
    assert(notify, "hook: a plugin set vim.notify to nil")
    return function(msg, level, opts)
        assert(msg ~= nil, "hook: a notification without a message")
        if (level or vim.log.levels.INFO) >= vim.log.levels.WARN then
            table.insert(_G.dot_test.notes, tostring(msg))
        end
        return notify(msg, level, opts)
    end
end

-- vim.notify lives behind the vim table's metatable from here on, so a later assignment is wrapped too
local notify = notify_wrap(vim.notify)
rawset(vim, "notify", nil)
local meta = getmetatable(vim)
assert(meta, "hook: vim has no metatable to watch notify through")
local index = meta.__index

meta.__index = function(t, key)
    if key == "notify" then
        return notify
    end

    if type(index) == "function" then
        return index(t, key)
    end

    return index and index[key]
end

meta.__newindex = function(t, key, value)
    if key == "notify" then
        notify = notify_wrap(value)
        return
    end

    rawset(t, key, value)
end

vim.api.nvim_create_autocmd("ColorScheme", {
    callback = function(event)
        _G.dot_test.colorscheme = event.match
    end,
})

vim.api.nvim_create_autocmd("User", {
    pattern = "VeryLazy",
    once = true,
    callback = function()
        _G.dot_test.very_lazy = true
    end,
})
