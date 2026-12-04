-- nvim.test.nu's python cases: `nvim --clean --headless -l python.lua <config/lua> <cases.json>`, each answer of
-- lib.python.find as a json line on stdout
local lua_dir, cases_file = arg[1], arg[2]
package.path = lua_dir .. "/?.lua;" .. package.path
local python = require("lib.python")

for _, case in ipairs(vim.json.decode(table.concat(vim.fn.readfile(cases_file), "\n"))) do
    vim.env.VIRTUAL_ENV = case.virtual_env ~= vim.NIL and case.virtual_env or nil
    vim.env.PATH = case.path
    io.stdout:write(vim.json.encode({ case = case.case, got = python.find(case.root) or vim.NIL }), "\n")
end
