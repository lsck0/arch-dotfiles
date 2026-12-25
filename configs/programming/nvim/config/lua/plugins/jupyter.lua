local function terminal_graphics()
    -- dot's headless runs see no terminal, yet they fetch and build image.nvim so a first start downloads nothing
    if vim.g.dot_probe or vim.g.dot_prefetch then
        assert(not vim.g.neovide, "jupyter: dot's runs are headless")
        return true
    end
    if vim.g.neovide then
        return false
    end
    local term = vim.env.TERM or ""
    return vim.env.GHOSTTY_RESOURCES_DIR ~= nil or vim.env.KITTY_WINDOW_ID ~= nil or term:find("kitty", 1, true) ~= nil
end

return {
    {
        "GCBallesteros/jupytext.nvim",
        event = { "BufReadCmd *.ipynb" }, -- load before its BufReadCmd runs
        opts = { style = "percent" },
    },
    {
        "benlubas/molten-nvim",
        version = "^1.0.0",
        build = ":UpdateRemotePlugins",
        dependencies = {
            {
                "3rd/image.nvim",
                cond = terminal_graphics,
                -- molten's image provider only: Snacks.image draws the images in docs
                lazy = true,
                opts = {
                    backend = "kitty",
                    processor = "magick_cli",
                    -- false, not {}: deep_extend keeps the default list; its WinNew hook throws on a deleted image's buffer
                    hijack_file_patterns = false,
                    integrations = {
                        markdown = { enabled = false },
                        asciidoc = { enabled = false },
                        typst = { enabled = false },
                        neorg = { enabled = false },
                        syslang = { enabled = false },
                    },
                },
            },
        },
        ft = { "python", "markdown", "quarto" },
        init = function()
            assert(not vim.g.molten_image_provider, "jupyter: molten reads the provider once, set before it loads")
            vim.g.molten_image_provider = terminal_graphics() and "image.nvim" or "none"
            vim.g.molten_output_win_max_height = 20
            vim.g.molten_auto_open_output = false
            vim.g.molten_wrap_output = true
            vim.g.molten_virt_text_output = true
            vim.g.molten_virt_lines_off_by_1 = true
        end,
        keys = {
            { "<leader>ji", "<cmd>MoltenInit<cr>", desc = "Init kernel" },
            { "<leader>je", "<cmd>MoltenEvaluateOperator<cr>", desc = "Evaluate operator" },
            { "<leader>jl", "<cmd>MoltenEvaluateLine<cr>", desc = "Evaluate line" },
            { "<leader>jv", ":<C-u>MoltenEvaluateVisual<cr>gv", mode = "v", desc = "Evaluate selection" },
            { "<leader>jr", "<cmd>MoltenReevaluateCell<cr>", desc = "Re-evaluate cell" },
            { "<leader>jd", "<cmd>MoltenDelete<cr>", desc = "Delete cell" },
            { "<leader>jo", "<cmd>MoltenShowOutput<cr>", desc = "Show output" },
            { "<leader>jh", "<cmd>MoltenHideOutput<cr>", desc = "Hide output" },
            { "<leader>jn", "<cmd>MoltenNext<cr>", desc = "Next cell" },
            { "<leader>jp", "<cmd>MoltenPrev<cr>", desc = "Previous cell" },
        },
    },
}
