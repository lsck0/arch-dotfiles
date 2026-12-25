return {
    {
        "jbyuki/nabla.nvim",
        ft = { "tex", "plaintex", "markdown" },
        keys = {
            { "<leader>lp", "<cmd>lua require('nabla').popup()<cr>", desc = "Math preview (popup)" },
            { "<leader>lP", "<cmd>lua require('nabla').toggle_virt()<cr>", desc = "Math inline preview toggle" },
        },
    },
    {
        "lervag/vimtex",
        ft = { "tex", "plaintex" },
        init = function()
            vim.g.vimtex_compiler_method = "latexmk"
            vim.g.vimtex_compiler_latexmk = {
                options = { "-verbose", "-file-line-error", "-synctex=1", "-interaction=nonstopmode" },
            }

            -- not vimtex's sioyek: its --inverse-search swaps synctex-edit for a headless nvim without vimtex
            vim.g.vimtex_view_method = "general"
            vim.g.vimtex_view_general_viewer = "sioyek"
            vim.g.vimtex_view_general_options = "--nofocus --forward-search-file @tex --forward-search-line @line @pdf"
            -- the compile-success autocmd below opens the viewer, a second opener would race it into two windows
            vim.g.vimtex_view_automatic = 0

            vim.g.vimtex_fold_enabled = 1
            vim.g.vimtex_format_enabled = 1
            vim.g.vimtex_toc_config = {
                name = "TOC",
                layers = { "content", "todo", "include" },
                split_width = 30,
                show_help = 0,
            }
            vim.g.tex_conceal = "abdmg"

            vim.g.vimtex_quickfix_mode = 2
            vim.g.vimtex_quickfix_open_on_warning = 0
            vim.g.vimtex_quickfix_ignore_filters = {
                "Underfull",
                "Overfull",
                "specifier changed to",
                "Token not allowed in a PDF string",
            }

            -- some colorschemes map Todo near the background, so \todo would render invisible
            local function draft_markers()
                assert(vim.fn.hlexists("DiagnosticWarn") == 1, "draft_markers: the group it links to does not exist")
                vim.api.nvim_set_hl(0, "texCmdTodo", { link = "DiagnosticWarn", bold = true })
                local link = vim.api.nvim_get_hl(0, { name = "texCmdTodo" }).link
                assert(link == "DiagnosticWarn", "draft_markers: texCmdTodo links to " .. tostring(link))
            end
            vim.api.nvim_create_autocmd("ColorScheme", { callback = draft_markers })
            draft_markers()

            -- scheduled: checktime in the autocmd never reloads
            vim.api.nvim_create_autocmd("User", {
                pattern = { "VimtexEventCompileSuccess", "VimtexEventCompileFailed" },
                callback = function(args)
                    local buf = args.buf
                    vim.schedule(function()
                        if vim.fn.getcmdwintype() == "" then
                            vim.cmd.checktime()
                        end
                        -- run in the tex buffer, else a moved cursor leaves vim.b.vimtex nil
                        if
                            args.match == "VimtexEventCompileSuccess"
                            and vim.api.nvim_buf_is_valid(buf)
                            and vim.b[buf].vimtex
                        then
                            vim.api.nvim_buf_call(buf, function()
                                vim.cmd.VimtexView()
                            end)
                        end
                    end)
                end,
            })
        end,
    },
}
