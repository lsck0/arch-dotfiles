-- no neotest adapter for Go: the test keys run go test in a terminal split, debug-nearest goes through nvim-dap-go
local root = vim.fs.root(0, { "go.mod" })

if not root or vim.fn.executable("go") == 0 then
    return
end

local package_dir = vim.fs.dirname(vim.api.nvim_buf_get_name(0))

-- jobstart, not :terminal: the -run pattern would go through the shell
local function go_test(dir, args)
    assert(args[#args]:sub(1, 1) == ".", "go_test: the last argument is the package path, not " .. args[#args])
    vim.cmd("botright new")
    assert(not vim.bo.modified, "go_test: a terminal needs an unmodified buffer")
    vim.fn.jobstart(vim.list_extend({ "go", "test" }, args), { cwd = dir, term = true })
end

vim.keymap.set("n", "<leader>nr", function()
    local line = vim.fn.search([[^func \%(Test\|Fuzz\|Example\)\w*(]], "bcnW")
    local name = line > 0 and vim.fn.getline(line):match("^func ([%w_]+)")
    if not name then
        vim.notify("go test: no test at or above the cursor", vim.log.levels.WARN)
        return
    end
    go_test(package_dir, { "-v", "-run", "^" .. name .. "$", "." })
end, { buffer = true, desc = "Test nearest (go)" })

vim.keymap.set("n", "<leader>nf", function()
    go_test(package_dir, { "." })
end, { buffer = true, desc = "Test package (go)" })

vim.keymap.set("n", "<leader>na", function()
    go_test(root, { "./..." })
end, { buffer = true, desc = "Test all (go)" })

vim.keymap.set("n", "<leader>nd", function()
    require("dap-go").debug_test()
end, { buffer = true, desc = "Debug nearest test (go)" })
