-- neotest-rust finds a test binary only under target/debug/deps/, where cargo before 1.100 put every one; newer
-- cargo builds them elsewhere, so debug-nearest got no program. Its own lookup first, then cargo's JSON executable
-- wherever it lies: the target whose source is the file, else the one whose source dir holds it, a lib before a bin.
local function cargo_test_binaries(root)
    assert(root ~= "", "cargo_test_binaries: cargo would test the cwd's crate")
    local out = vim.system(
        { "cargo", "test", "--no-run", "--quiet", "--message-format=json" },
        { cwd = root, text = true }
    )
        :wait()
    if out.code ~= 0 then
        local reason = vim.trim(out.stderr or ""):match("[^\n]*$")
        vim.notify(("neotest: cargo test --no-run exited %d: %s"):format(out.code, reason), vim.log.levels.ERROR)
    end
    local found = {}
    for line in (out.stdout or ""):gmatch("[^\n]+") do
        local ok, msg = pcall(vim.json.decode, line)
        if ok and type(msg) == "table" and msg.reason == "compiler-artifact" and type(msg.executable) == "string" then
            table.insert(
                found,
                { src = msg.target.src_path, exe = msg.executable, lib = vim.tbl_contains(msg.target.kind, "lib") }
            )
        end
    end
    return found
end

local function patch_rust_test_binary()
    local dap = require("neotest-rust.dap")
    assert(dap.get_test_binary, "neotest-rust: no get_test_binary to patch")
    local original = dap.get_test_binary
    local source = debug.getinfo(original, "S").source
    assert(source:find("neotest-rust", 1, true), "neotest-rust: get_test_binary is patched already, by " .. source)
    dap.get_test_binary = function(root, path)
        local exe = original(root, path)
        assert(vim.startswith(path, "/"), "neotest-rust: cargo names absolute sources, compared with " .. path)
        if exe then
            return exe
        end
        local best, best_len = nil, -1
        for _, t in ipairs(cargo_test_binaries(root)) do
            if t.src == path then
                return t.exe
            end
            local dir = vim.fs.dirname(t.src) .. "/"
            local len = #dir + (t.lib and 1 or 0)
            if path:sub(1, #dir) == dir and len > best_len then
                best, best_len = t.exe, len
            end
        end
        return best
    end
end

return {
    {
        "nvim-neotest/neotest",
        dependencies = {
            "nvim-neotest/nvim-nio",
            "nvim-lua/plenary.nvim",
            "nvim-treesitter/nvim-treesitter",
            "nvim-neotest/neotest-python",
            "rouge8/neotest-rust",
            "marilari88/neotest-vitest",
        },
        keys = {
            { "<leader>nr", "<cmd>lua require('neotest').run.run()<cr>", desc = "Test nearest" },
            { "<leader>nf", "<cmd>lua require('neotest').run.run(vim.fn.expand('%'))<cr>", desc = "Test file" },
            { "<leader>na", "<cmd>lua require('neotest').run.run(vim.fn.getcwd())<cr>", desc = "Test all" },
            { "<leader>nl", "<cmd>lua require('neotest').run.run_last()<cr>", desc = "Test last" },
            {
                "<leader>nd",
                "<cmd>lua require('neotest').run.run({ strategy = 'dap' })<cr>",
                desc = "Debug nearest test",
            },
            { "<leader>ns", "<cmd>lua require('neotest').summary.toggle()<cr>", desc = "Test summary" },
            { "<leader>no", "<cmd>lua require('neotest').output.open({ enter = true })<cr>", desc = "Test output" },
            { "<leader>nw", "<cmd>lua require('neotest').watch.toggle()<cr>", desc = "Test watch (file)" },
            { "<leader>nx", "<cmd>lua require('neotest').run.stop()<cr>", desc = "Test stop" },
        },
        config = function()
            patch_rust_test_binary()
            require("neotest").setup({
                adapters = {
                    require("neotest-rust")({ dap_adapter = "codelldb" }),
                    require("neotest-python")({ dap = { justMyCode = false } }),
                    require("neotest-vitest"),
                },
            })
        end,
    },
}
