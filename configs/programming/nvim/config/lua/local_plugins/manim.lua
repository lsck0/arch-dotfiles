-- renders manim scenes from a python buffer that imports manim; the binary is creating/manim's venv
local M = {}

-- the lines searched for the import; a scene file imports manim at its top
local IMPORT_SCAN_LINES = 50
local IMPORT_PATTERN = "^%s*from manim"
local IMPORT_PATTERN_PLAIN = "^%s*import manim"

-- the open render terminal, closed before the next render opens its own
local last

local function imports_manim(buf)
    for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, IMPORT_SCAN_LINES, false)) do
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
    return vim.fn.getline(row):match("^class%s+([%w_]+)")
end

local function render(flags, whole_file)
    local target = { vim.api.nvim_buf_get_name(0) }
    if not whole_file then
        local scene = scene_at_cursor()
        if not scene then
            vim.notify("manim: no scene class at or above the cursor", vim.log.levels.WARN)
            return
        end
        table.insert(target, scene)
    end
    vim.cmd.update()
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
