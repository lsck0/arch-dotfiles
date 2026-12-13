vim.g.mapleader = " "
require("options")

-- neovim 0.13.0's ui2.lua:147 maps the pager's q without the opts table nvim_buf_set_keymap requires, so opening the
-- pager raises "Expected Lua table"; default it until a release passes one
if vim.fn.has("nvim-0.13.1") == 0 then
    local set_keymap = vim.api.nvim_buf_set_keymap
    vim.api.nvim_buf_set_keymap = function(buf, mode, lhs, rhs, opts)
        return set_keymap(buf, mode, lhs, rhs, opts or {})
    end
end

-- before plugins so their startup messages land in it
require("vim._core.ui2").enable({ msg = { targets = "msg" } })

local lazypath = vim.fn.stdpath("data") .. "/lazy/lazy.nvim"
local lazy_missing = not vim.uv.fs_stat(lazypath)

-- dot's plan-time probes set vim.g.dot_probe (--cmd): they never touch the network, so without lazy no plugins load
if lazy_missing and vim.g.dot_probe then
    return
end

if lazy_missing then
    local lazyrepo = "https://github.com/folke/lazy.nvim.git"
    local out = vim.fn.system({ "git", "clone", "--filter=blob:none", "--branch=stable", lazyrepo, lazypath })

    -- at its lazy-lock.json pin: lazy records its own commit there on first start, so newest stable moves the pin
    if vim.v.shell_error == 0 then
        local ok, lock = pcall(function()
            return vim.json.decode(table.concat(vim.fn.readfile(vim.fn.stdpath("config") .. "/lazy-lock.json"), "\n"))
        end)

        local pin = ok and lock["lazy.nvim"] and lock["lazy.nvim"].commit

        if pin then
            out = vim.fn.system({ "git", "-C", lazypath, "checkout", "--quiet", pin })
        end
    end

    if vim.v.shell_error ~= 0 then
        vim.api.nvim_echo({
            { "Failed to clone lazy.nvim:\n", "ErrorMsg" },
            { out, "WarningMsg" },
        }, true, {})

        -- headless (dot's prefetch) has no key to press: waiting for one hangs it forever
        if #vim.api.nvim_list_uis() > 0 then
            vim.api.nvim_echo({ { "Press any key to exit..." } }, true, {})
            vim.fn.getchar()
        end

        os.exit(1)
    end
end

vim.opt.rtp:prepend(lazypath)

require("lazy").setup({
    spec = {
        { "nvim-lua/plenary.nvim" },
        { import = "plugins" },
        { import = "languages" },
    },
    -- dot's plan-time probes set vim.g.dot_probe (--cmd): never clone missing plugins as a side effect of planning
    install = { missing = not vim.g.dot_probe },
})

require("theme").apply_from_marker()

require("autocmds")
require("filetype")
require("mappings")

require("local_plugins.init")
