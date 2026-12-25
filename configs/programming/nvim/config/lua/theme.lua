local M = {}

local json_read = require("lib.json_read")

local WAL = (vim.env.XDG_CACHE_HOME or (vim.env.HOME .. "/.cache")) .. "/wal/"
local MARKER = WAL .. "nvim_theme"
local STYLE_JSON = (vim.env.XDG_CONFIG_HOME or (vim.env.HOME .. "/.config")) .. "/dotfiles/style.json"

-- every themes/*.json by name (nvim.test.nu); wal draws a theme no colorscheme ports from its palette
local COLORSCHEMES = {
    ["alucard"] = "wal",
    ["atuel"] = "wal",
    ["atuel-light"] = "wal",
    ["ayu-dark"] = "ayu-dark",
    ["ayu-light"] = "ayu-light",
    ["ayu-mirage"] = "ayu-mirage",
    ["bamboo"] = "bamboo",
    ["bamboo-light"] = "bamboo-light",
    ["carbonfox"] = "carbonfox",
    ["catppuccin-frappe"] = "catppuccin-frappe",
    ["catppuccin-latte"] = "catppuccin-latte",
    ["catppuccin-macchiato"] = "catppuccin-macchiato",
    ["catppuccin-mocha"] = "catppuccin-mocha",
    ["cyberdream"] = "cyberdream",
    ["cyberdream-light"] = "cyberdream-light",
    ["dayfox"] = "dayfox",
    ["dracula"] = "dracula",
    ["edge-dark"] = "edge",
    ["edge-light"] = "edge",
    ["everforest-dark"] = "everforest",
    ["everforest-dark-soft"] = "everforest",
    ["everforest-light"] = "everforest",
    ["everforest-light-soft"] = "everforest",
    ["flexoki-dark"] = "flexoki-dark",
    ["flexoki-light"] = "flexoki-light",
    ["github-dark"] = "github_dark",
    ["github-light"] = "github_light",
    ["gruber-darker"] = "gruber-darker",
    ["gruber-darker-light"] = "wal",
    ["gruvbox-dark"] = "gruvbox",
    ["gruvbox-dark-soft"] = "gruvbox",
    ["gruvbox-light"] = "gruvbox",
    ["gruvbox-light-soft"] = "gruvbox",
    ["iceberg-dark"] = "iceberg",
    ["iceberg-light"] = "iceberg",
    ["kanagawa"] = "kanagawa-wave",
    ["kanagawa-lotus"] = "kanagawa-lotus",
    ["kanso-mist"] = "kanso-mist",
    ["kanso-pearl"] = "kanso-pearl",
    ["kanso-zen"] = "kanso-zen",
    ["light-owl"] = "wal",
    ["melange-dark"] = "melange",
    ["melange-light"] = "melange",
    ["modus-operandi"] = "modus_operandi",
    ["modus-vivendi"] = "modus_vivendi",
    ["monokai"] = "monokai",
    ["moonfly"] = "moonfly",
    ["night-owl"] = "night-owl",
    ["nightfox"] = "nightfox",
    ["nord"] = "nord",
    ["one-dark"] = "onedark",
    ["one-light"] = "onedark",
    ["playstation"] = "wal",
    ["playstation-light"] = "wal",
    ["poimandres"] = "poimandres",
    ["poimandres-white"] = "wal",
    ["pywal"] = "wal",
    ["rose-pine"] = "rose-pine-main",
    ["rose-pine-dawn"] = "rose-pine-dawn",
    ["rose-pine-moon"] = "rose-pine-moon",
    ["selenized-dark"] = "selenized",
    ["selenized-light"] = "selenized",
    ["shien"] = "wal",
    ["shien-light"] = "wal",
    ["solarized-dark"] = "solarized",
    ["solarized-dawn"] = "solarized",
    ["terafox"] = "terafox",
    ["tokyo-night"] = "tokyonight-night",
    ["tokyo-night-day"] = "tokyonight-day",
    ["tokyo-night-storm"] = "tokyonight-storm",
    ["vesper"] = "vesper",
    ["vesper-light"] = "wal",
    ["void"] = "tokyonight-night",
    ["zenbones"] = "zenbones",
    ["zenbones-light"] = "zenbones",
}

-- the plugin keeps the last variant set, so every theme of that colorscheme sets its own
local EVERFOREST_BACKGROUND = {
    ["everforest-dark"] = "medium",
    ["everforest-dark-soft"] = "soft",
    ["everforest-light"] = "medium",
    ["everforest-light-soft"] = "soft",
}

local GRUVBOX_CONTRAST = {
    ["gruvbox-dark"] = "",
    ["gruvbox-dark-soft"] = "soft",
    ["gruvbox-light"] = "",
    ["gruvbox-light-soft"] = "soft",
}

-- no marker (or an empty one) means the stock theme; a bad name or a failed apply falls back to FALLBACK
local DEFAULT = "ayu-dark"
local FALLBACK = "wal"

local AYU_LINENR = { ["ayu-dark"] = "#636A72", ["ayu-light"] = "#8A9199", ["ayu-mirage"] = "#6C7A8B" }
assert(COLORSCHEMES[DEFAULT], "theme: the stock theme has no colorscheme, " .. DEFAULT)
assert(
    #vim.api.nvim_get_runtime_file("colors/" .. FALLBACK .. ".lua", false) > 0,
    "theme: the fallback needs no plugin, yet colors/" .. FALLBACK .. ".lua is not there"
)
for name, colorscheme in pairs(COLORSCHEMES) do
    assert(
        (colorscheme == "everforest") == (EVERFOREST_BACKGROUND[name] ~= nil),
        "theme: only everforest keeps a background, and every one of its themes sets it: " .. name
    )
    assert(
        (colorscheme == "gruvbox") == (GRUVBOX_CONTRAST[name] ~= nil),
        "theme: only gruvbox keeps a contrast, and every one of its themes sets it: " .. name
    )
end
for name, color in pairs(AYU_LINENR) do
    assert(COLORSCHEMES[name] == name, "theme: no ayu colorscheme " .. name)
    assert(color:match("^#%x%x%x%x%x%x$"), "theme: not a color, " .. color)
end

local CLEAR_BG = {
    "Normal",
    "NormalNC",
    "Comment",
    "Constant",
    "Special",
    "Identifier",
    "Statement",
    "PreProc",
    "Type",
    "Underlined",
    "Todo",
    "String",
    "Function",
    "Conditional",
    "Repeat",
    "Operator",
    "Structure",
    "LineNr",
    "NonText",
    "SignColumn",
    "CursorLine",
    "CursorLineNr",
    "StatusLineNC",
    "EndOfBuffer",
    "TabLine",
    "TabLineFill",
    "WinSeparator",
}

local CLEAR_BG_PREFIX = "^Buffer"
-- neovide shows its window through only where a cell takes Normal's bg, so there the bars clear and Normal keeps its own
local NEOVIDE_KEEP = { Normal = true, NormalNC = true }
-- the sidebar tree is a split like the editor: its window takes Normal's bg, which neovide draws as the same glass
local SIDEBAR_NORMAL = { NeoTreeNormal = "Normal", NeoTreeNormalNC = "NormalNC", NeoTreeEndOfBuffer = "EndOfBuffer" }
local CLEAR_FG_BG = { "BufferCurrent", "BufferOffset", "BufferVisible", "StatusLine" }
-- fg-only frame and picker groups (ayu's FloatBorder, gruvbox's TelescopeNormal) take NormalFloat's opaque bg
local FLOAT_FILL = { "FloatBorder", "FloatTitle", "FloatFooter", "TelescopeNormal", "TelescopeBorder" }

-- snacks defines these at the first notification with Normal and a fg-only frame, so they are set here
local NOTIFIER_LEVEL_FG = {
    Error = "DiagnosticError",
    Warn = "DiagnosticWarn",
    Info = "DiagnosticInfo",
    Debug = "NonText",
    Trace = "NonText",
}

local NOTIFIER_PARTS = { "Border", "Title", "Footer", "Icon" }

for name in pairs(NEOVIDE_KEEP) do
    assert(vim.tbl_contains(CLEAR_BG, name), "theme: neovide keeps a bg nothing clears, " .. name)
end
for name, target in pairs(SIDEBAR_NORMAL) do
    assert(vim.tbl_contains(CLEAR_BG, target), "theme: the sidebar would stay opaque through " .. target)
    assert(not vim.tbl_contains(CLEAR_BG, name), "theme: cleared, then linked again: " .. name)
end
for _, name in ipairs(CLEAR_FG_BG) do
    assert(not vim.tbl_contains(CLEAR_BG, name), "theme: cleared twice, " .. name)
end
for _, name in ipairs(FLOAT_FILL) do
    assert(not vim.tbl_contains(CLEAR_BG, name), "theme: filled and cleared, " .. name)
end
assert(not vim.tbl_contains(CLEAR_BG, "NormalFloat"), "theme: the floats take their bg from it")

local function luminance(rgb)
    assert(rgb >= 0, "luminance: a negative color " .. rgb)
    assert(rgb <= 0xffffff, "luminance: more than 24 bits, " .. rgb)
    local function channel(shift)
        local c = bit.band(bit.rshift(rgb, shift), 0xff) / 255
        return c <= 0.03928 and c / 12.92 or ((c + 0.055) / 1.055) ^ 2.4
    end
    return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
end

local function contrast(a, b)
    local la, lb = luminance(a), luminance(b)
    local ratio = (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05)
    assert(ratio >= 1, "contrast: below that of a color with itself, " .. ratio)
    return ratio
end

local style = json_read(STYLE_JSON) or {}

-- links by hand: with link = false nvim resolves through the current window's winhighlight (the dashboard's bg)
local LINK_DEPTH_MAX = 100

local function hl_get(name)
    assert(name ~= "", "hl_get: an empty name reads every group at once")
    local hl = vim.api.nvim_get_hl(0, { name = name })
    for _ = 1, LINK_DEPTH_MAX do
        if not hl.link then
            return hl
        end
        hl = vim.api.nvim_get_hl(0, { name = hl.link })
    end
    return {}
end

local function background_from_wal()
    local colors = json_read(WAL .. "colors.json")
    local hex = colors and colors.special and colors.special.background
    local rgb = hex and tonumber(hex:match("^#(%x%x%x%x%x%x)$") or "", 16)
    if not rgb or not style.light_luminance then
        return nil
    end
    return luminance(rgb) >= style.light_luminance and "light" or "dark"
end

local function selection_apply()
    local accent = hl_get("Function").fg or hl_get("Title").fg
    local normal = hl_get("Normal")
    if not accent or not normal.fg then
        return
    end
    local text = normal.fg
    if normal.bg and contrast(accent, normal.bg) > contrast(accent, normal.fg) then
        text = normal.bg
    end
    if style.text_ratio and contrast(accent, text) < style.text_ratio then
        text = luminance(accent) >= style.white_text_luminance_max and 0x000000 or 0xffffff
    end
    vim.api.nvim_set_hl(0, "PmenuSel", { fg = text, bg = accent, bold = true })
    assert(hl_get("PmenuSel").bg == accent, "selection_apply: the selection is not the accent")
    vim.api.nvim_set_hl(0, "BlinkCmpMenuSelection", { link = "PmenuSel" })
end

-- the completion menu is a float like the rest: kanagawa's and others' tinted Pmenu stood out among them
local MENU_FILL = { "Pmenu", "PmenuSbar" }
for _, name in ipairs(MENU_FILL) do
    assert(not vim.tbl_contains(CLEAR_BG, name), "theme: the menu's bg would be cleared again, " .. name)
end

local function menu_apply()
    local float_bg = hl_get("NormalFloat").bg
    if not float_bg then
        return
    end
    for _, name in ipairs(MENU_FILL) do
        local hl = hl_get(name)
        hl.bg = float_bg
        vim.api.nvim_set_hl(0, name, hl)
        assert(hl_get(name).bg == float_bg, "menu_apply: " .. name .. " is no float")
    end
    vim.api.nvim_set_hl(0, "BlinkCmpMenuBorder", { link = "FloatBorder" })
end

-- render-markdown links its heading rows to these whole groups, so a fg (kanagawa's red DiffDelete) recoloured the
-- heading text; set first, a bg-only row beats its default link, and a theme's own rows stay
local HEADING_ROW_SOURCES = { "DiffText", "DiffAdd", "DiffChange", "DiffDelete", "Visual", "CursorColumn" }
local HEADING_LEVELS = 6
assert(#HEADING_ROW_SOURCES == HEADING_LEVELS, "theme: markdown has six heading levels")

local function heading_rows_apply()
    for level, source in ipairs(HEADING_ROW_SOURCES) do
        local name = "RenderMarkdownH" .. level .. "Bg"
        local bg = hl_get(source).bg
        if bg and not next(vim.api.nvim_get_hl(0, { name = name })) then
            vim.api.nvim_set_hl(0, name, { bg = bg })
            assert(not hl_get(name).fg, "heading_rows_apply: a fg recolours the heading text")
        end
    end
end

local function separator_apply()
    local dim = hl_get("NonText").fg or hl_get("WinSeparator").fg
    vim.api.nvim_set_hl(0, "WinSeparator", { fg = dim, ctermfg = 8 })
    assert(hl_get("WinSeparator").fg == dim, "separator_apply: the separator keeps the theme's color")
end

local function background_clear(hl, name)
    if hl.link or not (hl.bg or hl.ctermbg) then
        return
    end
    hl.bg, hl.ctermbg = nil, nil
    vim.api.nvim_set_hl(0, name, hl)
    assert(not hl_get(name).bg, "background_clear: " .. name .. " keeps its bg")
end

-- After every ColorScheme handler; in neovide a cleared Normal bg is near-black, so neovide_normal_opacity fades it
local function transparency_apply()
    for _, name in ipairs(CLEAR_BG) do
        if not (vim.g.neovide and NEOVIDE_KEEP[name]) then
            background_clear(hl_get(name), name)
        end
    end
    for name, hl in pairs(vim.api.nvim_get_hl(0, {})) do
        if name:find(CLEAR_BG_PREFIX) then
            background_clear(hl, name)
        end
    end
    for _, name in ipairs(CLEAR_FG_BG) do
        local hl = hl_get(name)
        hl.fg, hl.bg, hl.ctermfg, hl.ctermbg = nil, nil, nil, nil
        vim.api.nvim_set_hl(0, name, hl)
    end
    for name, target in pairs(SIDEBAR_NORMAL) do
        vim.api.nvim_set_hl(0, name, { link = target })
        assert(vim.api.nvim_get_hl(0, { name = name }).link == target, "transparency_apply: no link from " .. name)
    end
    local float_bg = hl_get("NormalFloat").bg
    for _, name in ipairs(FLOAT_FILL) do
        local hl = hl_get(name)
        if next(hl) and not hl.bg then
            hl.bg = float_bg
            vim.api.nvim_set_hl(0, name, hl)
        end
    end
    for level, fg_group in pairs(NOTIFIER_LEVEL_FG) do
        vim.api.nvim_set_hl(0, "SnacksNotifier" .. level, { link = "NormalFloat" })
        local frame = { fg = hl_get(fg_group).fg, bg = float_bg }
        for _, part in ipairs(NOTIFIER_PARTS) do
            vim.api.nvim_set_hl(0, "SnacksNotifier" .. part .. level, frame)
        end
    end
    assert(hl_get("NormalFloat").bg == float_bg, "transparency_apply: the floats' source changed under them")
    assert(vim.g.neovide or not hl_get("Normal").bg, "transparency_apply: a terminal's Normal stays opaque")
end

local current = nil

local function overrides_apply()
    local linenr = AYU_LINENR[current]
    if linenr then
        vim.api.nvim_set_hl(0, "LineNr", { fg = linenr })
    end
    selection_apply()
    menu_apply()
    heading_rows_apply()
    separator_apply()
    vim.schedule(transparency_apply)
end

local group = vim.api.nvim_create_augroup("theme-overrides", { clear = true })

vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = overrides_apply })

-- barbar and lualine load after the first colorscheme
vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "VeryLazy",
    once = true,
    callback = function()
        vim.schedule(transparency_apply)
    end,
})

function M.apply(name)
    name = name and name ~= "" and name or DEFAULT
    current = name
    local colorscheme = COLORSCHEMES[name]
    if not colorscheme then
        colorscheme = FALLBACK
        vim.schedule(function()
            vim.notify(
                "theme: '" .. name .. "' has no colorscheme entry, falling back to " .. FALLBACK,
                vim.log.levels.WARN
            )
        end)
    end
    if EVERFOREST_BACKGROUND[name] then
        vim.g.everforest_background = EVERFOREST_BACKGROUND[name]
    end
    if GRUVBOX_CONTRAST[name] then
        require("gruvbox").setup({ contrast = GRUVBOX_CONTRAST[name] })
    end
    if colorscheme == "onedark" then
        -- onedark keeps a light style it once loaded with, even on a dark background
        vim.g.onedark_config = nil
    end
    local background = background_from_wal()
    if background and background ~= vim.o.background then
        -- unset first: setting 'background' reloads the outgoing colorscheme
        vim.g.colors_name = nil
        vim.o.background = background
        assert(vim.o.background == background, "apply: the background stays " .. vim.o.background)
    end
    -- a colorscheme clears only when colors_name is set
    vim.cmd.highlight("clear")
    local ok, err = pcall(vim.cmd.colorscheme, colorscheme)
    if not ok then
        vim.schedule(function()
            vim.notify(
                "theme: failed to apply '" .. name .. "', falling back to " .. FALLBACK .. "\n" .. tostring(err),
                vim.log.levels.WARN
            )
        end)
        pcall(vim.cmd.colorscheme, FALLBACK)
    end
    assert(current == name, "apply: a colorscheme's handler switched the theme to " .. current)
end

function M.apply_from_marker()
    local f = io.open(MARKER, "r")
    if not f then
        M.apply(nil)
        return
    end
    local name = f:read("*l")
    f:close()
    M.apply(name and name:gsub("%s+$", "") or nil)
end

return M
