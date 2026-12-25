vim.keymap.set({ "n", "i", "x", "s" }, "<C-s>", "<cmd>w<CR>", { desc = "Save file" })
vim.keymap.set("i", "<C-c>", "<ESC>", { desc = "Escape insert mode" })
-- a double Esc, not C-e: zsh, lazygit and Claude Code need C-e, and a single Esc still reaches the program
vim.keymap.set("t", "<Esc><Esc>", [[<C-\><C-n>]], { desc = "Exit terminal mode" })

vim.keymap.set("n", "<M-x>", "@", { desc = "Apply macro (@)" })

-- silent: with cmdheight 0 every "1 change; before #3" pops the message window; the undotree (<leader>u) has the history
for lhs, desc in pairs({ u = "Undo", ["<C-r>"] = "Redo" }) do
    vim.keymap.set("n", lhs, function()
        vim.cmd("silent normal! " .. vim.v.count1 .. vim.keycode(lhs))
    end, { desc = desc })
end

if vim.g.neovide then
    local ZOOM_STEP = 1.1
    local zoom = require("lib.neovide_zoom")
    zoom.setup()

    -- every mode, a terminal's too: a zoom key that waits for normal mode reads as broken
    local function map(keys, desc, action)
        assert(type(action) == "function", "mappings: the zoom acts in every mode, a key sequence would be typed")
        for _, lhs in ipairs(keys) do
            vim.keymap.set({ "n", "x", "s", "i", "c", "t" }, lhs, action, { desc = desc })
        end
    end

    map({ "<C-=>", "<C-+>", "<C-kPlus>" }, "Neovide zoom in", function()
        zoom.step(ZOOM_STEP)
    end)

    map({ "<C-->", "<C-kMinus>" }, "Neovide zoom out", function()
        zoom.step(1 / ZOOM_STEP)
    end)

    map({ "<C-0>", "<C-k0>" }, "Neovide zoom reset", zoom.reset)
end

vim.keymap.set("n", "<Esc>", "<cmd>nohlsearch<CR>", { desc = "Clear search highlight" })

vim.keymap.set("n", "<leader>x", "<cmd>normal gcc<CR>", { desc = "Toggle comment (line, gcc)" })
vim.keymap.set("v", "<leader>x", "<ESC><cmd>normal gvgc<CR>", { desc = "Toggle comment (selection, gc)" })

vim.keymap.set("n", "<C-d>", "<C-d>zz", { desc = "Half page down (centered)" })
vim.keymap.set("n", "<C-u>", "<C-u>zz", { desc = "Half page up (centered)" })
vim.keymap.set("n", "n", "nzzzv", { desc = "Next search match (centered)" })
vim.keymap.set("n", "N", "Nzzzv", { desc = "Prev search match (centered)" })

-- inside the float M-t hides it again; buffer-local, so other terminals (claude's split) still get the key
local TERMINAL_FLOAT = { win = { keys = { hide_float = { "<M-t>", "hide", mode = "t", desc = "Hide terminal" } } } }

vim.keymap.set("n", "<M-t>", function()
    Snacks.terminal.toggle(nil, TERMINAL_FLOAT)
end, { desc = "Toggle terminal (float)" })

vim.keymap.set("n", "<M-w>", "<cmd>lua Snacks.bufdelete()<CR>", { desc = "Close buffer (keep layout)" })

-- :bd closes every window on the buffer, and with only neo-tree left its close_if_last_window quits nvim
vim.api.nvim_create_user_command("Bdelete", function(o)
    local bufs = vim.tbl_map(function(arg)
        return tonumber(arg) or vim.fn.bufnr(arg)
    end, o.fargs)
    assert(#bufs == #o.fargs, ("Bdelete: %d buffers for %d arguments"):format(#bufs, #o.fargs))

    if vim.tbl_contains(bufs, -1) then
        return vim.notify("Bdelete: no matching buffer for " .. o.args, vim.log.levels.ERROR)
    end

    for _, buf in ipairs(bufs[1] and bufs or { 0 }) do
        Snacks.bufdelete({ buf = buf, force = o.bang })
    end
end, { nargs = "*", bang = true, complete = "buffer", desc = "Close buffers (keep layout)" })

-- only the bare command at the start of the line: ranges and :bd inside other commands stay native
for _, lhs in ipairs({ "bd", "bdelete" }) do
    vim.keymap.set("ca", lhs, function()
        return vim.fn.getcmdtype() == ":" and vim.fn.getcmdline() == lhs and "Bdelete" or lhs
    end, { expr = true, desc = ":" .. lhs .. " keeping the layout" })
end

vim.keymap.set("n", "<M-q>", "<cmd>tabclose <CR>", { desc = "Close tab" })
vim.keymap.set("n", "<M-c>", "<cmd>tabnew <CR>", { desc = "New tab" })

for i = 1, 5 do
    vim.keymap.set("n", "<M-" .. i .. ">", "<cmd>tabn " .. i .. "<CR>", { desc = "Go to tab " .. i })
end

for key, dir in pairs({ h = "left", j = "down", k = "up", l = "right" }) do
    vim.keymap.set("n", "<C-" .. key .. ">", function()
        local resize = require("smart-splits")["resize_" .. dir]
        assert(resize, "mappings: smart-splits resizes no " .. dir)
        resize()
    end, { desc = "Resize split " .. dir })

    -- tmux's pane keys: past the last split they move on to the next tmux pane
    vim.keymap.set({ "n", "t" }, "<M-" .. key:upper() .. ">", function()
        local move = require("smart-splits")["move_cursor_" .. dir]
        assert(move, "mappings: smart-splits moves no " .. dir)
        move()
    end, { desc = "Move to split " .. dir })
end

vim.keymap.set("n", "<leader>w", "<cmd>WinShift<CR>", { desc = "Move window (WinShift)" })

local function quickfix_cycle(step, wrap)
    assert(vim.fn.exists(":" .. step) == 2, "quickfix_cycle: no command " .. step)
    assert(vim.fn.exists(":" .. wrap) == 2, "quickfix_cycle: no command " .. wrap)
    assert((step == "cnext") == (wrap == "cfirst"), "quickfix_cycle: " .. step .. " does not wrap to " .. wrap)
    if vim.fn.getqflist({ size = 0 }).size == 0 then
        return vim.notify("quickfix list is empty")
    end
    if not pcall(vim.cmd[step]) then
        vim.cmd[wrap]()
    end
end

local function trouble_cycle(step, wrap)
    local actions = require("trouble.config.actions")
    assert(actions[step], "trouble_cycle: trouble has no action " .. step)
    assert(actions[wrap], "trouble_cycle: trouble has no action " .. wrap)
    assert((step == "next") == (wrap == "first"), "trouble_cycle: " .. step .. " does not wrap to " .. wrap)
    local view = require("trouble").open({ refresh = false })
    if not view then
        return
    end
    view:action(function(self, ctx)
        local row = vim.api.nvim_win_get_cursor(self.win.win)[1]
        actions[step](self, ctx)
        if vim.api.nvim_win_get_cursor(self.win.win)[1] == row then
            actions[wrap](self, ctx)
        end
    end, { jump = true })
end

for lhs, cycle in pairs({
    ["<C-n>"] = { quickfix_cycle, "cnext", "cfirst", "Next quickfix item" },
    ["<C-S-n>"] = { quickfix_cycle, "cprev", "clast", "Prev quickfix item" },
    ["]t"] = { trouble_cycle, "next", "first", "Next trouble item" },
    ["[t"] = { trouble_cycle, "prev", "last", "Prev trouble item" },
}) do
    vim.keymap.set("n", lhs, function()
        cycle[1](cycle[2], cycle[3])
    end, { desc = cycle[4] })
end

local function tb(fn, args)
    return function()
        local picker = require("telescope.builtin")[fn]
        assert(picker, "mappings: telescope has no picker " .. fn)
        picker(args)
    end
end

vim.keymap.set(
    "n",
    "<leader>fc",
    tb("find_files", { cwd = require("lib.dotfiles") }),
    { desc = "Find files (dotfiles)" }
)

vim.keymap.set("n", "<leader>ff", tb("find_files"), { desc = "Find files" })

-- fw is muscle memory, fg the conventional key
for _, lhs in ipairs({ "<leader>fg", "<leader>fw" }) do
    vim.keymap.set("n", lhs, tb("live_grep"), { desc = "Live grep" })
end

vim.keymap.set("n", "<leader>fb", tb("buffers"), { desc = "Buffers" })
vim.keymap.set("n", "<leader>fr", tb("oldfiles"), { desc = "Recent files" })
vim.keymap.set("n", "<leader>fh", tb("help_tags"), { desc = "Help tags" })
vim.keymap.set("n", "<leader>fk", tb("keymaps"), { desc = "Keymaps" })
vim.keymap.set("n", "<leader>f:", tb("commands"), { desc = "Commands" })
vim.keymap.set("n", "<leader>f*", tb("grep_string"), { desc = "Grep word under cursor" })
vim.keymap.set("n", "<leader>fC", "<cmd>lua require('lib.citation').pick()<CR>", { desc = "Citations (insert key)" })
vim.keymap.set("n", "<leader>fp", "<cmd>lua require('lib.projects').pick()<CR>", { desc = "Projects" })
vim.keymap.set("n", "<leader>le", tb("diagnostics"), { desc = "Diagnostics (telescope)" })
vim.keymap.set("n", "<leader>lf", tb("lsp_references"), { desc = "LSP references" })
vim.keymap.set("n", "<leader>ls", tb("lsp_dynamic_workspace_symbols"), { desc = "Workspace symbols" })

vim.keymap.set("n", "<leader>lF", function()
    require("conform").format({ async = true, lsp_format = "fallback" })
end, { desc = "Format buffer" })

local virtual_text_saved

vim.keymap.set("n", "<leader>lv", function()
    local config = vim.diagnostic.config()

    if config.virtual_lines then
        vim.diagnostic.config({ virtual_lines = false, virtual_text = virtual_text_saved })
    else
        virtual_text_saved = config.virtual_text
        vim.diagnostic.config({ virtual_lines = { current_line = false }, virtual_text = false })
    end
end, { desc = "Toggle virtual_lines diagnostics" })

vim.api.nvim_create_autocmd("LspAttach", {
    group = vim.api.nvim_create_augroup("lsp-keymaps", { clear = true }),
    callback = function(ev)
        pcall(vim.lsp.inlay_hint.enable, true, { bufnr = ev.buf })
        local function map(lhs, rhs, desc)
            assert(rhs, "mappings: nvim's lsp has nothing for " .. lhs)
            vim.keymap.set("n", lhs, rhs, { buffer = ev.buf, desc = desc })
        end
        map("<leader>ld", vim.lsp.buf.definition, "Go to definition")
        map("<leader>li", vim.lsp.buf.hover, "Hover info")
        map("<leader>lo", vim.diagnostic.open_float, "Open diagnostic float")
        map("<leader>la", vim.lsp.buf.code_action, "Code action")
        map("<leader>ln", function()
            vim.diagnostic.jump({ count = 1, float = true })
        end, "Next diagnostic")
        map("<leader>lr", vim.lsp.buf.rename, "Rename symbol")
    end,
})

local function toggle_venn()
    assert(vim.fn.exists(":VBox") == 2, "toggle_venn: no VBox to draw with")
    local boxes = { Down = "j", Up = "k", Right = "l", Left = "h" }
    if not vim.b.venn_enabled then
        vim.b.venn_enabled = true
        vim.cmd("setlocal ve=all")
        for arrow, motion in pairs(boxes) do
            vim.keymap.set("n", "<S-" .. arrow .. ">", "<C-v>" .. motion .. ":VBox<CR>", { buffer = 0 })
        end
        vim.keymap.set("v", "f", ":VBox<CR>", { buffer = 0 })
        assert(vim.wo.virtualedit == "all", "toggle_venn: a box needs the cursor past the line's end")
    else
        vim.cmd("setlocal ve=")
        for arrow in pairs(boxes) do
            vim.keymap.del("n", "<S-" .. arrow .. ">", { buffer = 0 })
        end
        vim.keymap.del("v", "f", { buffer = 0 })
        vim.b.venn_enabled = nil
    end
end

vim.keymap.set("n", "<leader>v", toggle_venn, { desc = "Toggle venn (draw boxes)" })

vim.keymap.set("n", "<leader>dt", function()
    -- dapui errors when dap is not loaded yet
    require("dap")
    require("dapui").toggle()
end, { desc = "Toggle DAP UI" })

vim.keymap.set("n", "<leader>b", "<cmd>DapToggleBreakpoint<CR>", { desc = "Toggle breakpoint" })

vim.keymap.set(
    "n",
    "<leader>B",
    "<cmd>lua require('dap').set_breakpoint(vim.fn.input('Condition: '))<CR>",
    { desc = "Conditional breakpoint" }
)

local function dap(fn)
    return function()
        local action = require("dap")[fn]
        assert(action, "mappings: dap has no " .. fn)
        action()
    end
end

vim.keymap.set("n", "<leader>dq", dap("terminate"), { desc = "Terminate session" })
vim.keymap.set("n", "<leader>dr", dap("restart"), { desc = "Restart session" })
vim.keymap.set("n", "<leader>dc", dap("run_to_cursor"), { desc = "Run to cursor" })

vim.keymap.set("n", "<leader>dR", function()
    require("dap").repl.toggle()
end, { desc = "Toggle REPL" })

vim.keymap.set({ "n", "v" }, "<leader>de", function()
    require("dap")
    require("dapui").eval()
end, { desc = "Evaluate expression (hover)" })

vim.keymap.set("n", "<F5>", "<cmd>DapContinue<CR>", { desc = "Debug: continue" })
vim.keymap.set("n", "<F10>", "<cmd>DapStepOver<CR>", { desc = "Debug: step over" })
vim.keymap.set("n", "<F11>", "<cmd>DapStepInto<CR>", { desc = "Debug: step into" })
vim.keymap.set("n", "<F12>", "<cmd>DapStepOut<CR>", { desc = "Debug: step out" })

vim.keymap.set("n", "<leader>e", "<cmd>lua require('lib.explorer').toggle()<CR>", { desc = "File explorer (neo-tree)" })
vim.keymap.set("n", "<leader>gs", "<cmd>G<CR>", { desc = "Git status (fugitive)" })
vim.keymap.set("n", "<leader>gg", "<cmd>lua Snacks.lazygit()<CR>", { desc = "Lazygit" })
vim.keymap.set("n", "<leader>gy", "<cmd>lua Snacks.gitbrowse()<CR>", { desc = "Open line in browser (git remote)" })

local function gitsigns(fn, args)
    return function()
        local action = require("gitsigns")[fn]
        assert(action, "mappings: gitsigns has no " .. fn)
        action(args)
    end
end

local function gitsigns_range(fn)
    return function()
        local action = require("gitsigns")[fn]
        assert(action, "mappings: gitsigns has no " .. fn)
        assert(vim.fn.mode():find("^[vV\22]"), "mappings: outside visual mode the range is one line, for " .. fn)
        action({ vim.fn.line("."), vim.fn.line("v") })
    end
end

-- ]c [c stay the native diff-mode jumps in a diff window and move between gitsigns hunks elsewhere
for lhs, direction in pairs({ ["]c"] = "next", ["[c"] = "prev" }) do
    vim.keymap.set("n", lhs, function()
        if vim.wo.diff then
            vim.cmd.normal({ lhs, bang = true })
        else
            require("gitsigns").nav_hunk(direction)
        end
    end, { desc = "Git hunk " .. direction })
end

vim.keymap.set("n", "<leader>ga", gitsigns("stage_hunk"), { desc = "Stage/unstage hunk" })
vim.keymap.set("v", "<leader>ga", gitsigns_range("stage_hunk"), { desc = "Stage/unstage selected lines" })
vim.keymap.set("n", "<leader>gr", gitsigns("reset_hunk"), { desc = "Reset hunk" })
vim.keymap.set("v", "<leader>gr", gitsigns_range("reset_hunk"), { desc = "Reset selected lines" })
vim.keymap.set("n", "<leader>gp", gitsigns("preview_hunk"), { desc = "Preview hunk" })
vim.keymap.set("n", "<leader>gb", gitsigns("blame_line", { full = true }), { desc = "Blame line (popup)" })
vim.keymap.set("n", "<leader>gB", gitsigns("toggle_current_line_blame"), { desc = "Toggle inline blame" })
vim.keymap.set("n", "<leader>gf", "<cmd>lua require('lib.worktree').pick()<CR>", { desc = "Git worktrees" })

vim.keymap.set(
    "n",
    "<leader>gc",
    "<cmd>lua require('lib.worktree').pick_branch()<CR>",
    { desc = "Git worktree for branch (switch or create)" }
)

vim.api.nvim_create_user_command("Worktree", function(o)
    require("lib.worktree").add(o.args)
end, { nargs = 1, desc = "Switch to or create the worktree for a branch" })

vim.keymap.set("n", "<leader>O", "<cmd>Oil . --float <CR>", { desc = "Oil file manager (float)" })
vim.keymap.set("n", "<leader>ss", "<cmd>lua require('grug-far').open()<CR>", { desc = "Search/replace (grug-far)" })

vim.keymap.set(
    "n",
    "<leader>sw",
    "<cmd>lua require('grug-far').open({ prefills = { search = vim.fn.expand('<cword>') } })<CR>",
    { desc = "Search/replace word under cursor" }
)

vim.keymap.set("n", "<leader>tt", "<cmd>Trouble diagnostics toggle<CR>", { desc = "Trouble diagnostics" })
vim.keymap.set("n", "<leader>ts", "<cmd>Trouble symbols toggle<CR>", { desc = "Trouble symbols" })
vim.keymap.set("n", "<leader>tl", "<cmd>Trouble lsp toggle<CR>", { desc = "Trouble LSP references" })
-- m shadows the builtin mark command on purpose: compile-mode muscle memory wins here
vim.keymap.set("n", "m", "<cmd>belowright Compile<CR>", { desc = "Compile (compile-mode)" })

local function term(cmd)
    assert(cmd:match("^%l"), "term: starts with a program, not " .. cmd)
    vim.cmd("botright 20split | terminal " .. cmd)
    assert(vim.bo.buftype == "terminal", "term: the split shows no terminal")
    vim.cmd("startinsert")
end

vim.api.nvim_create_user_command("Perf", function(o)
    local file = (o.args ~= "" and o.args) or "perf.data"
    local esc = vim.fn.shellescape(file)

    local collapser = vim.fn.executable("stackcollapse-perf.pl") == 1 and "stackcollapse-perf.pl"
        or (vim.fn.executable("inferno-collapse-perf") == 1 and "inferno-collapse-perf" or nil)

    if file:match("%.data$") then
        if collapser then
            term("perf script -i " .. esc .. " | " .. collapser .. " | flamelens")
        else
            vim.fn.jobstart({ "hotspot", file }, { detach = true })
        end
    else
        term("flamelens " .. esc)
    end
end, { nargs = "?", complete = "file", desc = "Explore perf dump (flamelens/hotspot)" })

vim.api.nvim_create_user_command("PerfGui", function(o)
    vim.fn.jobstart({ "hotspot", (o.args ~= "" and o.args) or "perf.data" }, { detach = true })
end, { nargs = "?", complete = "file", desc = "Open perf.data in hotspot (GUI)" })

vim.keymap.set("n", "<leader>pf", "<cmd>Perf<CR>", { desc = "Perf flamegraph (flamelens)" })
vim.keymap.set("n", "<leader>pg", "<cmd>PerfGui<CR>", { desc = "Perf in hotspot (GUI)" })

vim.api.nvim_create_user_command("CargoFlamegraph", function(o)
    term("cargo flamegraph" .. (o.args ~= "" and (" " .. o.args) or ""))
end, { nargs = "*", desc = "cargo flamegraph (writes flamegraph.svg)" })

vim.api.nvim_create_user_command("PerfRecord", function(o)
    term("perf record -g -- " .. o.args)
end, { nargs = "+", complete = "shellcmd", desc = "perf record -g a command -> perf.data" })

vim.keymap.set("n", "<leader>pc", "<cmd>CargoFlamegraph<CR>", { desc = "cargo flamegraph" })
vim.keymap.set("n", "<leader>pr", ":PerfRecord ", { desc = "perf record a command" })

-- not Tab: where the terminal sends Tab and C-i alike it would take jump-forward
vim.keymap.set("n", "]b", "<cmd>BufferNext<CR>", { desc = "Next buffer" })
vim.keymap.set("n", "[b", "<cmd>BufferPrevious<CR>", { desc = "Prev buffer" })
