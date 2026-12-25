-- no neotest adapter for OCaml: the test keys run dune's own runner for the project in a terminal split
local root = vim.fs.root(0, { "dune-project" })

if not root or vim.fn.executable("dune") == 0 then
    return
end

local function dune_test(args)
    assert(#args <= 1, "dune_test: one dir or flag, not " .. table.concat(args, " "))
    assert(
        not vim.startswith(args[1] or "", "/"),
        "dune_test: dune takes a dir below --root, not " .. tostring(args[1])
    )
    return function()
        vim.cmd("botright split")
        vim.cmd.terminal({ args = vim.list_extend({ "dune", "test", "--root", root }, args) })
    end
end

-- the test file's own dir alone, as neotest's file run; dune runs every test below a dir it is given
vim.keymap.set("n", "<leader>nf", function()
    dune_test({ vim.fs.relpath(root, vim.fn.expand("%:p:h")) or "." })()
end, { buffer = true, desc = "Test file (dune)" })

vim.keymap.set("n", "<leader>na", dune_test({}), { buffer = true, desc = "Test all (dune)" })
vim.keymap.set("n", "<leader>nw", dune_test({ "--watch" }), { buffer = true, desc = "Test watch (dune)" })
