return {
    { "chrisgrieser/nvim-early-retirement", event = "VeryLazy", opts = { retirementAgeMins = 3 } },
    {
        "folke/flash.nvim",
        event = "VeryLazy",
        opts = {},
        keys = {
            { "s", "<cmd>lua require('flash').jump()<cr>", mode = { "n", "x", "o" }, desc = "Flash jump" },
            { "S", "<cmd>lua require('flash').treesitter()<cr>", mode = { "n", "x", "o" }, desc = "Flash treesitter" },
            { "r", "<cmd>lua require('flash').remote()<cr>", mode = "o", desc = "Remote flash" },
            {
                "R",
                "<cmd>lua require('flash').treesitter_search()<cr>",
                mode = { "o", "x" },
                desc = "Treesitter search",
            },
        },
    },
    { "hat0uma/csvview.nvim", ft = "csv", opts = { parser = { comments = { "#", "//" } } } },
    { "jbyuki/venn.nvim", cmd = { "VBox", "VBoxD", "VBoxH", "VBoxO" } },
    {
        "mg979/vim-visual-multi",
        keys = {
            { "<M-d>", mode = { "n", "x" }, desc = "Multi-cursor: find under" },
            { "<C-Down>", desc = "Multi-cursor: add below" },
            { "<C-Up>", desc = "Multi-cursor: add above" },
        },
        init = function()
            -- M-d, not M-n: herdr binds alt+n to next_agent and would swallow it
            vim.g.VM_maps = { ["Find Under"] = "<M-d>", ["Find Subword Under"] = "<M-d>" }
            vim.g.VM_show_warnings = 0
        end,
    },
    {
        "smart-splits-nvim/smart-splits.nvim",
        -- not lazy: the backend marks the tmux pane as vim (@pane-is-vim) only once loaded
        lazy = false,
        dependencies = { { "smart-splits-nvim/backend-tmux", main = "smart-splits-backend-tmux" } },
        -- outside tmux (plain ghostty, herdr) plain window movement is the intended fallback
        opts = { mux = { backend = "smart-splits-backend-tmux", warn_if_unusable = false } },
    },
    { "nacro90/numb.nvim", event = "VeryLazy", opts = {} },
    {
        "nosduco/remote-sshfs.nvim",
        cmd = {
            "RemoteSSHFSConnect",
            "RemoteSSHFSEdit",
            "RemoteSSHFSDisconnect",
            "RemoteSSHFSFindFiles",
            "RemoteSSHFSLiveGrep",
        },
        dependencies = { "nvim-telescope/telescope.nvim", "nvim-lua/plenary.nvim" },
        -- the mount base defaults to ~/.sshfs
        opts = { mounts = { base_dir = vim.fn.stdpath("state") .. "/sshfs/" } },
    },
    { "sindrets/winshift.nvim", cmd = "WinShift" },
    { "tpope/vim-repeat" },
    { "zeioth/garbage-day.nvim", event = "VeryLazy", opts = {} },
    {
        "ziontee113/icon-picker.nvim",
        cmd = { "IconPickerNormal", "IconPickerInsert", "IconPickerYank" },
        opts = { disable_legacy_commands = true },
    },
    {
        "laytan/cloak.nvim",
        -- a telescope preview of an .env is cloaked too, so that event loads it as well
        event = { "BufReadPre *.env*", "BufNewFile *.env*", "User TelescopePreviewerLoaded" },
        opts = { cloak_character = "#", patterns = { { file_pattern = { "*.env*" }, cloak_pattern = "=.+" } } },
    },
    {
        "trixnz/sops.nvim",
        -- not lazy: its BufReadPost decrypt must be registered before the first sops file opens
        lazy = false,
        opts = { disabled = false },
        keys = { { "<leader>ks", "<cmd>SopsToggle<cr>", desc = "Sops: toggle transparent en/decryption" } },
    },
    {
        "folke/twilight.nvim",
        cmd = "Twilight",
        opts = {
            treesitter = true,
            expand = {
                "enum_specifier",
                "for_statement",
                "function_definition",
                "if_statement",
                "preproc_function_def",
                "preproc_if",
                "struct_specifier",
                "type_definition",
                "while_statement",
            },
        },
    },
    { "folke/zen-mode.nvim", cmd = "ZenMode", opts = {} },

    {
        "dijeferson/gpg.nvim",
        -- every event its *.gpg autocmds take, so it loads before any of them acts on such a file
        event = {
            "BufReadPre *.gpg",
            "FileReadPre *.gpg",
            "BufNewFile *.gpg",
            "BufFilePost *.gpg",
            "BufWriteCmd *.gpg",
        },
        opts = { use_armor = true, allow_clipboard = true, show_progress = "toast" },
    },
    {
        "icarios-dev/privymd.nvim",
        ft = "markdown",
        config = function()
            -- its BufWriteCmd writes every *.md itself and fires neither write event, so format on save and the rest never
            -- ran there; a buffer with a gpg fence holds decrypted text and stays without them
            local group = vim.api.nvim_create_augroup("privymd-write-events", { clear = true })
            local function fire(event)
                assert(event == "BufWritePre" or event == "BufWritePost", "privymd: no write event " .. event)
                vim.api.nvim_create_autocmd("BufWriteCmd", {
                    desc = "Fire " .. event .. " around privymd's own write",
                    group = group,
                    pattern = "*.md",
                    callback = function(args)
                        for _, line in ipairs(vim.api.nvim_buf_get_lines(args.buf, 0, -1, false)) do
                            if line:match("^```+gpg%s*$") then
                                return
                            end
                        end
                        vim.api.nvim_exec_autocmds(event, { buffer = args.buf })
                    end,
                })
                local made = vim.api.nvim_get_autocmds({ group = group, event = "BufWriteCmd" })
                assert(#made == (event == "BufWritePre" and 1 or 2), ("privymd: %s is handler %d"):format(event, #made))
            end
            -- autocmds run in the order they were made: before its write, then after it
            fire("BufWritePre")
            require("privymd").setup({ auto_decrypt = true, auto_encrypt = true })
            fire("BufWritePost")
        end,
    },
    {
        "matthandzel/taskwarrior.nvim",
        main = "taskwarrior",
        cmd = "Tw",
        -- its global keys (opts below); the filter, sort and group keys exist only in its task buffers
        keys = {
            { "<leader>Ta", desc = "Task capture" },
            { "<leader>Tt", desc = "Tasks" },
            { "<leader>Tpa", desc = "Register cwd as project" },
            { "<leader>Tc", desc = "Pick context" },
            { "<leader>Tv", desc = "Pick view" },
            { "<leader>Tr", desc = "Pick report" },
            { "<leader>TF", desc = "Feedback" },
        },
        opts = {
            capture_key = "<leader>Ta",
            open_key = "<leader>Tt",
            filter_key = "<leader>Tf",
            sort_key = "<leader>Ts",
            group_key = "<leader>Tg",
            project_add_key = "<leader>Tpa",
            context_key = "<leader>Tc",
            view_key = "<leader>Tv",
            report_key = "<leader>Tr",
            feedback = { feedback_key = "<leader>TF", hint_on_error = false },
        },
    },

    { "nvzone/showkeys", event = "VeryLazy", opts = { timeout = 1, maxkeys = 5, position = "top-right" } },
}
