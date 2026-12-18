return {
    { "folke/todo-comments.nvim", event = "VeryLazy", opts = {} },

    {
        "MeanderingProgrammer/render-markdown.nvim",
        ft = "markdown",
        dependencies = { "nvim-treesitter/nvim-treesitter", "echasnovski/mini.nvim" },
        keys = {
            {
                "<C-Space>",
                function()
                    local cursor = vim.api.nvim_win_get_cursor(0)[1]
                    local other = vim.fn.mode() == "n" and cursor or vim.fn.line("v")
                    local first, last = math.min(cursor, other), math.max(cursor, other)
                    local lines = vim.api.nvim_buf_get_lines(0, first - 1, last, true)
                    for i, line in ipairs(lines) do
                        lines[i] = line:gsub("^(%s*%S+%s+)%[([ xX])%]", function(marker, state)
                            return marker .. (state == " " and "[x]" or "[ ]")
                        end)
                    end
                    vim.api.nvim_buf_set_lines(0, first - 1, last, true, lines)
                end,
                mode = { "n", "x" },
                ft = "markdown",
                desc = "Toggle checkbox(es)",
            },
        },
        opts = {
            completions = { lsp = { enabled = true } },
            checkbox = { unchecked = { icon = "\u{25a1} " }, checked = { icon = "\u{2714} " } },
            -- not "hide": mermaid images anchor to the fence and would vanish
            code = { border = "thin" },
            -- The cursor's line stays rendered outside insert: a double-click's first click put the cursor there, the
            -- line turned raw and wider, and the second click selected whatever the raw text had under the mouse.
            render_modes = { "n", "c", "t", "v", "V", "\22", "no" },
            anti_conceal = {
                disabled_modes = { "n", "v", "V", "\22", "no" },
                ignore = { code_background = true, code_border = true, code_language = true },
            },
            win_options = { concealcursor = { rendered = "nvc" } },
        },
    },

    {
        "nvim-orgmode/orgmode",
        ft = "org",
        cmd = "Org",
        -- the global keys of its <leader>m prefix, reachable before an org file was opened
        keys = {
            { "<leader>ma", "<cmd>lua require('orgmode').action('agenda.prompt')<cr>", desc = "org agenda" },
            { "<leader>mc", "<cmd>lua require('orgmode').action('capture.prompt')<cr>", desc = "org capture" },
        },
        opts = {
            org_agenda_files = "~/sync/notes/**/*.org",
            org_default_notes_file = "~/sync/notes/refile.org",
            mappings = { prefix = "<leader>m" },
        },
    },
}
