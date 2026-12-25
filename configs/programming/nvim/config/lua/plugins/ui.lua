local LATEX_IMAGES = [[
(displayed_equation (#set! image.ext "math.tex")) @image.content @image

((math_environment (#set! image.ext "math.tex")) @image.content @image
  (#not-has-ancestor? @image "displayed_equation" "math_environment"))

(graphics_include (_ (path) @image.src)) @image
]]

-- the density pdfs (documents and math) rasterize at; snacks reads a png's size as pixels / dpi * 96 * terminal scale
local PDF_DPI = 192
-- css pixels per inch, snacks' unit for a png's size
local CSS_DPI = 96
assert(PDF_DPI % CSS_DPI == 0, "ui: snacks scales a pdf page by a whole factor")

-- Pads a formula to whole cells: snacks rounds each side up and the terminal stretches the image into that box.
local function math_args()
    local term = Snacks.image.terminal.size()
    local plain = { "-density", PDF_DPI, "{src}[{page}]", "-trim" }
    -- a terminal that reports no pixel size gives 0-wide cells
    if term.cell_width <= 0 or term.cell_height <= 0 then
        return plain
    end
    local k = PDF_DPI / (CSS_DPI * term.scale)
    local w, h = term.cell_width * k, term.cell_height * k
    assert(w > 0, "math_args: the formula would be padded to a cell of width " .. w)
    assert(h > 0, "math_args: the formula would be padded to a cell of height " .. h)
    local extent = ("%%[fx:floor(ceil(w/%f)*%f)]x%%[fx:floor(ceil(h/%f)*%f)]"):format(w, w, h, h)
    return vim.list_extend(plain, { "+repage", "-background", "none", "-gravity", "center", "-extent", extent })
end

return {
    { "nvim-tree/nvim-web-devicons" },

    { "folke/tokyonight.nvim", lazy = true },
    { "Shatur/neovim-ayu", lazy = true },
    { "catppuccin/nvim", name = "catppuccin", lazy = true, opts = { term_colors = true } },
    { "shaunsingh/nord.nvim", lazy = true },
    { "ellisonleao/gruvbox.nvim", lazy = true },
    { "oxfist/night-owl.nvim", lazy = true },
    { "Mofiqul/dracula.nvim", lazy = true },
    { "navarasu/onedark.nvim", lazy = true },
    { "EdenEast/nightfox.nvim", lazy = true },
    { "rebelot/kanagawa.nvim", lazy = true },
    { "rose-pine/neovim", name = "rose-pine", lazy = true },
    { "sainnhe/everforest", lazy = true },
    { "sainnhe/edge", lazy = true },
    { "projekt0n/github-nvim-theme", lazy = true },
    { "miikanissi/modus-themes.nvim", lazy = true },
    { "scottmckendry/cyberdream.nvim", lazy = true },
    -- bamboo-light sets an option of the config its setup creates
    { "ribru17/bamboo.nvim", lazy = true, opts = {} },
    { "kepano/flexoki-neovim", lazy = true },
    { "savq/melange-nvim", lazy = true },
    { "bluz71/vim-moonfly-colors", lazy = true },
    { "cocopon/iceberg.vim", lazy = true },
    { "olivercederborg/poimandres.nvim", lazy = true },
    { "webhooked/kanso.nvim", lazy = true },
    { "datsfilipe/vesper.nvim", lazy = true },
    {
        "zenbones-theme/zenbones.nvim",
        lazy = true,
        -- its plain vim colorscheme, without the lush.nvim dependency
        init = function()
            vim.g.zenbones_compat = 1
        end,
    },
    { "tanvirtin/monokai.nvim", lazy = true },
    { "ishan9299/nvim-solarized-lua", lazy = true },
    { "calind/selenized.nvim", lazy = true },
    { "blazkowolf/gruber-darker.nvim", lazy = true },

    { "romgrk/barbar.nvim", event = "VeryLazy", opts = { sidebar_filetypes = { ["neo-tree"] = true } } },

    {
        "nvim-lualine/lualine.nvim",
        event = "VeryLazy",
        -- lualine_c calls the global dropbar(), defined only once dropbar loaded
        dependencies = { "Bekaboo/dropbar.nvim" },
        opts = {
            options = {
                theme = "glass",
                globalstatus = true,
                refresh = { refresh_time = 250 },

                section_separators = { left = "", right = "" },
                component_separators = { left = "::", right = "::" },
            },
            sections = {
                lualine_a = { "mode" },
                lualine_b = { "branch", "diff", "diagnostics" },
                lualine_c = {
                    {
                        function()
                            return "%{%v:lua.dropbar()%}"
                        end,
                    },
                    -- [RO] read-only, [+] modified, [-] not modifiable
                    "%r%m",
                },
                -- encoding and line endings only where they differ from utf-8 and unix
                lualine_x = {
                    {
                        "encoding",
                        show_bomb = true,
                        cond = function()
                            local encoding = vim.bo.fileencoding
                            return vim.bo.bomb or (encoding ~= "" and encoding ~= "utf-8")
                        end,
                    },
                    {
                        "fileformat",
                        symbols = { dos = "crlf", mac = "cr" },
                        cond = function()
                            return vim.bo.fileformat ~= "unix"
                        end,
                    },
                    "filetype",
                },
                lualine_y = {},
                lualine_z = { "location" },
            },
        },
    },

    { "xiyaowong/virtcolumn.nvim", event = "VeryLazy" },

    { "HiPhish/rainbow-delimiters.nvim", event = { "BufReadPost", "BufNewFile" } },

    {
        "NvChad/nvim-colorizer.lua",
        event = "VeryLazy",
        opts = {
            user_default_options = {
                mode = "virtualtext",
                virtualtext_inline = true,
                names = false,
                tailwind = false,
                always_update = true,
                suppress_deprecation = true,
            },
            filetypes = {
                "*",
                css = { names = true, tailwind = true },
                scss = { names = true, tailwind = true },
                sass = { names = true, tailwind = true },
                less = { names = true, tailwind = true },
                html = { names = true, tailwind = true },
                javascriptreact = { tailwind = true },
                typescriptreact = { tailwind = true },
            },
        },
    },

    {
        "folke/snacks.nvim",
        priority = 1000,
        opts = {
            bigfile = { enabled = true },
            -- the start page of a bare `nvim`; the session key reports when there is none (lib.session)
            dashboard = {
                enabled = true,
                preset = {
                    keys = {
                        {
                            icon = "\u{f002} ",
                            key = "f",
                            desc = "Find File",
                            action = ":lua Snacks.dashboard.pick('files')",
                        },
                        { icon = "\u{f15b} ", key = "n", desc = "New File", action = ":ene | startinsert" },
                        {
                            icon = "\u{f022} ",
                            key = "g",
                            desc = "Find Text",
                            action = ":lua Snacks.dashboard.pick('live_grep')",
                        },
                        {
                            icon = "\u{f0c5} ",
                            key = "r",
                            desc = "Recent Files",
                            action = ":lua Snacks.dashboard.pick('oldfiles')",
                        },
                        {
                            icon = "\u{f423} ",
                            key = "c",
                            desc = "Config",
                            action = ":lua Snacks.dashboard.pick('files', {cwd = vim.fn.stdpath('config')})",
                        },
                        {
                            icon = "\u{e348} ",
                            key = "s",
                            desc = "Restore Session",
                            action = ":lua require('lib.session').load()",
                        },
                        { icon = "\u{f04b2} ", key = "L", desc = "Lazy", action = ":Lazy" },
                        { icon = "\u{f426} ", key = "q", desc = "Quit", action = ":qa" },
                    },
                },
                sections = {
                    { section = "header" },
                    { section = "keys", gap = 1, padding = 1 },
                    {
                        icon = " ",
                        title = "Recent Files",
                        section = "recent_files",
                        cwd = true,
                        indent = 2,
                        padding = 1,
                    },
                    {
                        icon = " ",
                        title = "Projects",
                        section = "projects",
                        indent = 2,
                        padding = 1,
                        action = function(dir)
                            require("lib.projects").open(dir)
                        end,
                    },
                    { section = "startup" },
                },
            },
            image = {
                enabled = true,
                doc = {
                    -- no hover float: on an unfinished \[ (no \]) its render fails into an empty bordered box
                    float = false,
                    max_width = 60,
                    max_height = 24,
                },
                convert = {
                    magick = {
                        math = math_args,
                        pdf = {
                            "-density",
                            PDF_DPI,
                            "{src}[0]",
                            "-background",
                            "white",
                            "-alpha",
                            "remove",
                        },
                    },
                },
                -- LATEX_IMAGES leaves inline math as source; display math renders through tectonic or pdflatex
                math = { enabled = true, latex = { font_size = "normalsize" } },
            },
            notifier = { enabled = true },
            indent = { enabled = true },
            scroll = { enabled = false },
            words = { enabled = true },
        },
        config = function(_, opts)
            require("snacks").setup(opts)
            -- no inline_formula: an inline image stretches to row height; set, not after/queries: the first in rtp wins
            vim.treesitter.query.set("latex", "images", LATEX_IMAGES)
            local inline = require("snacks.image.inline")
            local conceal = inline.conceal
            assert(conceal, "ui: snacks' inline image has no conceal to extend")
            function inline:conceal()
                conceal(self)
                if vim.fn.mode():sub(1, 1) == "i" then
                    for _, img in pairs(self.imgs) do
                        img:hide()
                    end
                end
            end
        end,
    },

    { "folke/trouble.nvim", cmd = "Trouble", opts = {} },

    { "yorickpeterse/nvim-pqf", event = "VeryLazy", main = "pqf", opts = {} },
}
