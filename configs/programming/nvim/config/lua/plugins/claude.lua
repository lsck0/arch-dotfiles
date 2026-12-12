return {
    {
        "coder/claudecode.nvim",
        dependencies = { "folke/snacks.nvim" },
        cmd = {
            "ClaudeCode",
            "ClaudeCodeFocus",
            "ClaudeCodeSend",
            "ClaudeCodeAdd",
            "ClaudeCodeDiffAccept",
            "ClaudeCodeDiffDeny",
        },
        keys = {
            { "<leader>cc", "<cmd>ClaudeCode<cr>", desc = "Toggle Claude Code" },
            { "<leader>cf", "<cmd>ClaudeCodeFocus<cr>", desc = "Focus Claude" },
            {
                "<leader>cs",
                "<cmd>ClaudeCodeSend<cr>",
                mode = { "n", "v" },
                desc = "Send selection to Claude",
            },
            { "<leader>cb", "<cmd>ClaudeCodeAdd %<cr>", desc = "Add current buffer to context" },
            { "<leader>ca", "<cmd>ClaudeCodeDiffAccept<cr>", desc = "Accept Claude diff" },
            { "<leader>cd", "<cmd>ClaudeCodeDiffDeny<cr>", desc = "Deny Claude diff" },
        },
        opts = {
            terminal = {
                split_side = "right",
                split_width_percentage = 0.35,
                -- a snacks window draws Normal as SnacksNormal, NormalFloat's opaque bg; the split is an editor
                -- window beside the sidebar, so it takes the editor's cleared Normal like the tree does
                snacks_win_opts = { wo = { winhighlight = "Normal:Normal,NormalNC:NormalNC" } },
            },
        },
    },
}
