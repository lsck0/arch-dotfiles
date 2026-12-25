-- nvim.test.nu's tier B, run by the started config (-c luafile): its start, every parser, every theme and theme-push,
-- each a {case, ok, want, got} row in the results file $DOT_TEST_INPUT names
local input = vim.json.decode(table.concat(vim.fn.readfile(vim.env.DOT_TEST_INPUT), "\n"))
assert(#input.fixtures > 0, "session: no fixture to open")
assert(#input.themes > 1, "session: a theme switch needs two themes")
assert(input.drain_ms > 0, "session: no time to drain in")
assert(input.push.wait_ms > input.drain_ms, "session: the push is judged after a drain of its own")
local rows = {}

local function report(case, ok, want, got)
    assert(type(ok) == "boolean", "report: " .. case .. " is judged by a " .. type(ok))
    assert(case ~= "", "report: a row without its case")
    table.insert(rows, {
        case = case,
        ok = ok,
        want = want == nil and vim.NIL or want,
        got = got == nil and vim.NIL or got,
    })
end

local function expect(case, want, got)
    report(case, vim.deep_equal(want, got), want, got)
end

-- every callback scheduled so far runs before the sentinel; one that never comes is a failure, never a pass
local function drain(case)
    local done = false
    vim.schedule(function()
        done = true
    end)
    expect(
        case .. ": drained",
        true,
        vim.wait(input.drain_ms, function()
            return done
        end)
    )
end

local function notes_take()
    assert(_G.dot_test, "notes_take: the hook did not run before the config")
    local notes = _G.dot_test.notes
    _G.dot_test.notes = {}
    assert(vim.islist(notes), "notes_take: the hook keeps its notes in order")
    return notes
end

local function messages_take()
    local output = vim.api.nvim_exec2("messages", { output = true }).output
    vim.cmd("messages clear")
    local left = vim.api.nvim_exec2("messages", { output = true }).output
    assert(left == "", "messages_take: a message is taken twice: " .. left)
    return output
end

local function phase_end(case)
    assert(case ~= "", "phase_end: names no phase")
    drain(case)
    expect(case .. ": no warning or error notified", {}, notes_take())
    expect(case .. ": no message", "", messages_take())
end

local function finish()
    assert(#rows > 0, "finish: nothing was checked")
    vim.fn.writefile({ vim.json.encode(rows) }, input.results)
    vim.cmd("qa!")
end

local function checks_run()
    -- start: headless has no UI to enter, which lazy waits for to load its VeryLazy plugins
    vim.api.nvim_exec_autocmds("UIEnter", { modeline = false })
    expect(
        "start: VeryLazy fired",
        true,
        vim.wait(input.drain_ms, function()
            return _G.dot_test.very_lazy
        end)
    )
    local lazy_plugins = require("lazy.core.config").plugins
    assert(next(lazy_plugins) ~= nil, "session: lazy knows no plugin, so none can fail")
    local lazy_plugin = require("lazy.core.plugin")
    local failed = {}
    for name, plugin in pairs(lazy_plugins) do
        if lazy_plugin.has_errors(plugin) then
            table.insert(failed, name)
        end
    end
    table.sort(failed)
    expect("start: no plugin failed", {}, failed)
    report("start: plugins loaded", require("lazy").stats().count > 0, "> 0", require("lazy").stats().count)
    expect("start: the marker's colorscheme", input.marker_scheme, _G.dot_test.colorscheme)
    for _, fixture in ipairs(input.fixtures) do
        vim.cmd.edit(vim.fn.fnameescape(fixture.path))
    end
    phase_end("start")
    for _, fixture in ipairs(input.fixtures) do
        if fixture.highlight then
            local buf = vim.fn.bufnr(fixture.path)
            assert(buf > 0, "session: the fixture is not open, " .. fixture.path)
            local case = "highlight " .. vim.fs.basename(fixture.path) .. " (" .. vim.bo[buf].filetype .. ")"
            expect(case, true, vim.treesitter.highlighter.active[buf] ~= nil)
        end
    end

    -- :bd natively closes the windows on the buffer, and with only neo-tree left close_if_last_window quits nvim;
    -- typed keys would echo the cmdline to stderr headless, so the abbreviation is asked with that cmdline faked
    local function windows_split()
        assert(#vim.api.nvim_tabpage_list_wins(0) > 0, "windows_split: a tab without a window")
        return #vim.tbl_filter(function(win)
            return vim.api.nvim_win_get_config(win).relative == ""
        end, vim.api.nvim_tabpage_list_wins(0))
    end
    local function abbreviation_expand(lhs, cmdline)
        local mapping = vim.fn.maparg(lhs, "c", true, true)
        assert(mapping.callback, "abbreviation_expand: no abbreviation " .. lhs)
        assert(mapping.expr == 1, "abbreviation_expand: " .. lhs .. " types what it returns")
        local getcmdtype, getcmdline = vim.fn.getcmdtype, vim.fn.getcmdline
        vim.fn.getcmdtype = function()
            return ":"
        end
        vim.fn.getcmdline = function()
            return cmdline
        end
        local ok, expanded = pcall(mapping.callback)
        vim.fn.getcmdtype, vim.fn.getcmdline = getcmdtype, getcmdline
        assert(vim.fn.getcmdtype() == "", "abbreviation_expand: the cmdline is still faked")
        return ok and expanded or tostring(expanded)
    end
    for _, lhs in ipairs({ "bd", "bdelete" }) do
        expect(":" .. lhs .. ": expands", "Bdelete", abbreviation_expand(lhs, lhs))
        expect(":" .. lhs .. ": in a range stays native", lhs, abbreviation_expand(lhs, "1,3" .. lhs))
    end
    vim.cmd.vsplit()
    vim.cmd.enew()
    local closed = vim.api.nvim_get_current_buf()
    local windows = windows_split()
    assert(windows > 1, "session: one window cannot show that the layout stays")
    vim.cmd("Bdelete")
    drain("bd")
    expect("bd: keeps the windows", windows, windows_split())
    expect("bd: deletes the buffer", 0, vim.fn.buflisted(closed))
    vim.cmd.only()
    phase_end("bd")

    -- markdown todos: <C-Space> toggles the box in the text; after a reload the heading carries no other plugin's marks
    local todo_file = vim.fn.tempname() .. ".md"
    vim.fn.writefile({ "- [ ] task", "", "### heading" }, todo_file)
    vim.cmd.edit(vim.fn.fnameescape(todo_file))
    assert(vim.bo.filetype == "markdown", "session: the todo file is " .. vim.bo.filetype)
    vim.fn.maparg("<C-Space>", "n", false, true).callback()
    expect("checkbox: toggles", "- [x] task", vim.api.nvim_get_current_line())
    vim.cmd.write()
    vim.fn.writefile({ "### heading", "", "- [x] task" }, todo_file)
    vim.cmd.checktime()
    local foreign = {}
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, { 0, 0 }, { 0, -1 }, { details = true })) do
        local group = mark[4].hl_group
        if group and not group:find("^RenderMarkdown") then
            table.insert(foreign, group)
        end
    end
    expect("checkbox: the reloaded heading's marks", {}, foreign)
    vim.cmd("bwipeout!")
    phase_end("checkbox")

    -- parsers
    for _, lang in ipairs(require("lib.treesitter_parsers")) do
        local ok, err = vim.treesitter.language.add(lang)
        report("parser " .. lang, ok == true, true, ok and true or tostring(err))
    end
    phase_end("parsers")

    -- themes
    -- as a theme switch does: the theme's palette as the wal colors, then the apply theme-push asks for
    for _, theme in ipairs(input.themes) do
        assert(theme.scheme ~= "", "session: no colorscheme to expect for " .. theme.name)
        vim.fn.writefile(vim.fn.readfile(theme.colors), input.wal_colors)
        _G.dot_test.colorscheme = nil
        require("theme").apply(theme.name)
        drain("theme " .. theme.name)
        expect("theme " .. theme.name .. ": no warning", {}, notes_take())
        expect("theme " .. theme.name .. ": its colorscheme", theme.scheme, _G.dot_test.colorscheme)
    end
    expect("themes: no message", "", messages_take())
end

-- theme-push from outside, over this session's own server socket in the sandbox runtime dir; nvim answers it only
-- from its main loop, so the push runs after this script returned and the session quits once it is judged
local function push_start()
    assert(vim.v.servername ~= "", "push_start: no socket for the push to reach")
    assert(input.push.theme ~= input.themes[#input.themes].name, "push_start: the theme is on already")
    vim.fn.writefile({ input.push.theme }, input.push.marker)
    _G.dot_test.colorscheme = nil
    local timer = vim.defer_fn(function()
        report("theme-push: exits within " .. input.push.wait_ms .. " ms", false, "exited", "running")
        finish()
    end, input.push.wait_ms)
    vim.system(input.push.command, { cwd = input.push.cwd, text = true }, function(pushed)
        vim.schedule(function()
            timer:stop()
            expect("theme-push: exits", { code = 0, stderr = "" }, { code = pushed.code, stderr = pushed.stderr })
            expect("theme-push: applies over " .. vim.v.servername, input.push.scheme, _G.dot_test.colorscheme)
            phase_end("theme-push")
            finish()
        end)
    end)
end

local ok, err = xpcall(checks_run, debug.traceback)

if not ok then
    report("session: runs", false, "no error", err)
    finish()
end

push_start()
