-- renders manim scenes from a python buffer that imports manim; the binary is creating/manim's venv
local M = {}

-- the lines searched for the import; a scene file imports manim at its top
local IMPORT_SCAN_LINES = 50
local IMPORT_PATTERN = "^%s*from manim"
local IMPORT_PATTERN_PLAIN = "^%s*import manim"

-- the open render terminal, closed before the next render opens its own
local last

local function imports_manim(buf)
    assert(vim.api.nvim_buf_is_loaded(buf), "imports_manim: an unloaded buffer shows no import")
    local head = vim.api.nvim_buf_get_lines(buf, 0, IMPORT_SCAN_LINES, false)
    assert(#head <= IMPORT_SCAN_LINES, "imports_manim: read the whole file")
    for _, line in ipairs(head) do
        if line:match(IMPORT_PATTERN) or line:match(IMPORT_PATTERN_PLAIN) then
            return true
        end
    end
    return false
end

-- the class around the cursor: the nearest top-level `class Name(` at or above it
local function scene_at_cursor()
    local row = vim.fn.search([[^class \h\w*\s*(]], "bcnW")
    if row == 0 then
        return nil
    end
    assert(row <= vim.fn.line("."), "scene_at_cursor: found a class below the cursor")
    local scene = vim.fn.getline(row):match("^class%s+([%w_]+)")
    assert(scene, "scene_at_cursor: the search and the match disagree on line " .. row)
    return scene
end

local function render(flags, whole_file)
    assert(vim.startswith(flags[1], "-"), "render: " .. flags[1] .. " would be read as the scene file")
    local target = { vim.api.nvim_buf_get_name(0) }
    if not whole_file then
        local scene = scene_at_cursor()
        if not scene then
            vim.notify("manim: no scene class at or above the cursor", vim.log.levels.WARN)
            return
        end
        table.insert(target, scene)
    end
    assert(whole_file == (#target == 1), "render: names a scene or takes the whole file")
    vim.cmd.update()
    assert(not vim.bo.modified, "render: manim reads the file, which lacks the buffer's changes")
    if last and last:valid() then
        last:close()
    end
    -- the terminal stays after the run, so a failed render's traceback can be read
    last = Snacks.terminal.open(vim.list_extend({ "manim", "render", unpack(flags) }, target), {
        cwd = vim.fn.expand("%:p:h"),
        interactive = false,
        win = { position = "bottom" },
    })
end

local KEYS = {
    { "r", { "-pql" }, false, "Render scene (preview, low)" },
    { "R", { "-pqh" }, false, "Render scene (preview, high)" },
    { "s", { "-psql" }, false, "Render last frame (preview)" },
    { "a", { "-aql" }, true, "Render all scenes (low)" },
}
local keys_seen = {}
for _, key in ipairs(KEYS) do
    assert(not keys_seen[key[1]], "manim: two renders on " .. key[1])
    assert(key[3] == (key[2][1]:find("a", 1, true) ~= nil), "manim: -a and the whole file go together, " .. key[2][1])
    assert(key[2][1]:find("q[lh]$"), "manim: no quality in " .. key[2][1])
    keys_seen[key[1]] = true
end

local function attach(buf)
    if vim.fn.executable("manim") == 0 or not imports_manim(buf) then
        return
    end
    for _, key in ipairs(KEYS) do
        vim.keymap.set("n", "<leader>M" .. key[1], function()
            render(key[2], key[3])
        end, { buffer = buf, desc = key[4] })
    end
end

function M.setup()
    vim.api.nvim_create_autocmd("FileType", {
        pattern = "python",
        group = vim.api.nvim_create_augroup("local_manim", { clear = true }),
        callback = function(ev)
            attach(ev.buf)
        end,
    })
end

return M
