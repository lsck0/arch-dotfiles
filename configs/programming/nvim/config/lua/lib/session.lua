-- persistence.load fails silently (sources under silent!), so a missing or failed restore is reported here

local M = {}

function M.load()
    local persistence = require("persistence")
    -- an option without them saves sessions that restore nothing, and load() has no way to tell
    assert(vim.o.sessionoptions:find("buffers", 1, true), "session: sessionoptions saves no buffers")
    assert(vim.o.sessionoptions:find("curdir", 1, true), "session: sessionoptions saves no cwd")
    local file = vim.iter({ persistence.current(), persistence.current({ branch = false }) }):find(function(path)
        return vim.fn.filereadable(path) == 1
    end)
    if not file then
        return vim.notify("session: none for " .. vim.fn.fnamemodify(vim.fn.getcwd(), ":~"), vim.log.levels.WARN)
    end
    vim.v.errmsg = ""
    persistence.load()
    if vim.v.errmsg ~= "" then
        vim.notify("session: " .. vim.v.errmsg, vim.log.levels.WARN)
    end
end

return M
