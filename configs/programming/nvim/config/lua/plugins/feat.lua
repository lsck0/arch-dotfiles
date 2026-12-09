return {
    {
        "ej-shafran/compile-mode.nvim",
        branch = "latest",
        cmd = { "Compile", "Recompile" },
        dependencies = { "m00qek/baleia.nvim" },
        config = function()
            vim.g.compile_mode = {
                ansi_color = { kind = "render" },
                -- blink's cmdline source replaces only the word under the cursor; whole-line items doubled the prefix
                input_word_completion = true,
                -- Emacs' table has no rustc/cargo entry; the level sits on the line above, so both count as errors.
                -- The panic line also fits gnu, which would take "thread 'main' panicked at src/x.rs" as the file.
                error_regexp_table = {
                    rust = { regex = [[^\s*--> \(.\{-1,}\):\([0-9]\+\):\([0-9]\+\)]], filename = 1, row = 2, col = 3 },
                    rust_panic = {
                        regex = [[panicked at \zs\(.\{-1,}\):\([0-9]\+\):\([0-9]\+\):\?$]],
                        filename = 1,
                        row = 2,
                        col = 3,
                        priority = 3,
                    },
                },
            }
            -- the builtin cd matcher runs first and takes `cd dir; cmd` as the directory `dir;`, so stop at shell separators
            local cd = require("compile-mode.config.internal").directory_change_matchers[1]
            cd.regex = [[\<cd \zs\([^ \t;&|]\+\)\ze]]
            cd._rx = vim.regex(cd.regex)
        end,
    },

    {
        "MagicDuck/grug-far.nvim",
        cmd = "GrugFar",
        opts = {},
    },

    {
        "dont-be-evil-company/kulala.nvim",
        -- last pure-lua release: later ones need a kulala-core binary behind a license token
        tag = "v5.3.4",
        -- its kulala-fmt submodule fails to check out from a newer clone; kulala-fmt is a system package
        submodules = false,
        ft = { "http", "rest" },
        keys = {
            { "<leader>rb", "<cmd>lua require('kulala').scratchpad()<cr>", desc = "Open scratchpad" },
            { "<leader>ro", "<cmd>lua require('kulala').open()<cr>", desc = "Open kulala" },
        },
        opts = {
            -- the rest of <leader>r; the two keys above only load kulala outside http buffers
            global_keymaps = true,
            global_keymaps_prefix = "<leader>r",
            kulala_keymaps_prefix = "",
        },
    },

    {
        "jiaoshijie/undotree",
        dependencies = "nvim-lua/plenary.nvim",
        config = true,
        keys = {
            { "<leader>u", "<cmd>lua require('undotree').toggle()<cr>", desc = "Undotree" },
        },
    },

    {
        "piersolenski/import.nvim",
        opts = { picker = "telescope" },
        keys = {
            { "<leader>i", "<cmd>lua require('import').pick()<cr>", desc = "Add import statement (picker)" },
        },
    },

    {
        "olrtg/nvim-emmet",
        keys = {
            {
                "<leader>E",
                function()
                    require("nvim-emmet").wrap_with_abbreviation()
                end,
                mode = { "n", "v" },
                desc = "Emmet wrap with abbreviation",
            },
        },
    },
}
