-- blink sets its insert keys on a buffer once, and skips a buffer that still holds any of them: when something removes
-- only some (seen: <CR>, <Up>, <Down>), Enter and the arrows move the cursor past the menu for the rest of the session.
-- This puts them back on the next InsertEnter and records who removed them.
local M = {}

local PREFIX = require("blink.cmp.keymap.apply").DESC_PREFIX
local LOG = vim.fn.stdpath("log") .. "/blink-keymaps.log"
-- the unwatched originals: heal's own removals are no culprit
local del, set = vim.api.nvim_buf_del_keymap, vim.api.nvim_buf_set_keymap

local function is_blink(map)
    return map and map.desc ~= nil and vim.startswith(map.desc, PREFIX)
end

local function buffer_map(buf, lhs)
    local key = vim.keycode(lhs)
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "i")) do
        if vim.keycode(map.lhs) == key then
            return map
        end
    end
end

local function record(what)
    local file = io.open(LOG, "a")
    if file then
        file:write(os.date("%F %T "), what, "\n\n")
        file:close()
    end
end

-- Lua callers only: a Vimscript :iunmap <buffer> shows up as missing keys in heal below, without a trace.
local function watch()
    local function check(buf, mode, lhs, opts, verb)
        if mode ~= "i" and mode ~= "!" then
            return
        end
        if opts and is_blink(opts) then
            return
        end
        local ok, map = pcall(buffer_map, buf == 0 and vim.api.nvim_get_current_buf() or buf, lhs)
        if ok and is_blink(map) then
            record(
                ("%s blink's %s in %s\n%s"):format(verb, lhs, vim.api.nvim_buf_get_name(buf), debug.traceback("", 3))
            )
        end
    end
    vim.api.nvim_buf_del_keymap = function(buf, mode, lhs)
        check(buf, mode, lhs, nil, "deleted")
        return del(buf, mode, lhs)
    end
    vim.api.nvim_buf_set_keymap = function(buf, mode, lhs, rhs, opts)
        check(buf, mode, lhs, opts, "overwrote")
        return set(buf, mode, lhs, rhs, opts)
    end
end

local function heal(mappings)
    local missing, present = {}, {}
    for lhs in pairs(mappings) do
        if is_blink(buffer_map(0, lhs)) then
            table.insert(present, lhs)
        else
            table.insert(missing, lhs)
        end
    end
    -- none present is blink's own business: disabled, or not applied yet
    if #missing == 0 or #present == 0 then
        return
    end
    table.sort(missing)
    record(("missing %s in %s, reapplied"):format(table.concat(missing, " "), vim.api.nvim_buf_get_name(0)))
    vim.notify(
        ("blink: %s were gone here and are back; who removed them: %s"):format(table.concat(missing, " "), LOG),
        vim.log.levels.WARN
    )
    for _, lhs in ipairs(present) do
        pcall(del, 0, "i", lhs)
    end
    require("blink.cmp.keymap.apply").keymap_to_current_buffer(mappings)
end

-- after blink.cmp's setup, so this InsertEnter runs after its own
function M.setup()
    local config = require("blink.cmp.config")
    local mappings = require("blink.cmp.keymap").get_mappings(config.keymap, "default")
    watch()
    vim.api.nvim_create_autocmd("InsertEnter", {
        group = vim.api.nvim_create_augroup("blink_keymaps", {}),
        callback = function()
            if config.enabled() then
                heal(mappings)
            end
        end,
    })
end

return M
