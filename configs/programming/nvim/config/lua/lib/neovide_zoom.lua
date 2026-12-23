-- Neovide draws whole rows of a whole pixel height and leaves the rest of the window empty under the last one, up to a
-- row. A zoom step lands on a row height that nearly fills the window, and what is left is split above and below. The
-- window's pixels come from Hyprland: anywhere else a step only scales, and the rest stays below.
local M = {}

local PADDING_PX = 4
-- how far from the asked size a step may land for a better fit
local SNAP = 0.04
local QUERY_TIMEOUT_MS = 200

-- the row height, once known, and the bounds of a row's height at scale 1 every measurement so far allows
local cell, unit_min, unit_max, font

local function query(what)
    local run = vim.system({ "hyprctl", "-j", what }, { text = true }):wait(QUERY_TIMEOUT_MS)
    local ok, answer = pcall(vim.json.decode, run.stdout or "")
    return run.code == 0 and ok and answer or {}
end

local function window_height()
    if not vim.env.HYPRLAND_INSTANCE_SIGNATURE then
        return nil
    end
    local pid = vim.uv.os_getppid()
    for _, client in ipairs(query("clients")) do
        if client.pid == pid then
            for _, monitor in ipairs(query("monitors")) do
                if monitor.id == client.monitor then
                    return math.floor(client.size[2] * monitor.scale + 0.5)
                end
            end
        end
    end
end

-- The largest row height the row count allows: a guess too small would only leave more below, one too large costs a row.
local function cell_measure(height)
    local scale = vim.g.neovide_scale_factor
    if font ~= vim.o.guifont then
        font, unit_min, unit_max = vim.o.guifont, 0, math.huge
    end
    local usable = height - vim.g.neovide_padding_top - vim.g.neovide_padding_bottom
    local most = math.floor(usable / vim.o.lines)
    local least = math.floor(usable / (vim.o.lines + 1)) + 1
    most = math.max(least, math.min(most, math.ceil(unit_max * scale)))
    if least == most then
        unit_min, unit_max = math.max(unit_min, (most - 1) / scale), math.min(unit_max, most / scale)
        -- a measurement taken mid-resize contradicts the others: start over from the next one
        if unit_min >= unit_max then
            unit_min, unit_max = 0, math.huge
        end
    end
    return most
end

local function rest(height, row)
    return (height - 2 * PADDING_PX) % row
end

-- Splits what the rows leave of the window above and below them.
function M.balance()
    local height = window_height()
    if not height then
        return
    end
    cell = cell_measure(height)
    local left = rest(height, cell)
    vim.g.neovide_padding_top = PADDING_PX + math.floor(left / 2)
    vim.g.neovide_padding_bottom = PADDING_PX + math.ceil(left / 2)
end

-- One step by factor, to the row height near it that leaves the least of the window empty.
function M.step(factor)
    local scale = vim.g.neovide_scale_factor
    local height = window_height()
    if not height then
        vim.g.neovide_scale_factor = scale * factor
        return
    end
    cell = cell or cell_measure(height)
    local wanted = cell * factor
    local best
    for row = math.ceil(wanted * (1 - SNAP)), math.floor(wanted * (1 + SNAP)) do
        local onward = (row - cell) * (factor - 1) > 0
        if onward and (not best or rest(height, row) < rest(height, best)) then
            best = row
        end
    end
    if not best then
        vim.g.neovide_scale_factor = scale * factor
        cell = nil
        return
    end
    local unit = unit_min and unit_min > 0 and (unit_min + unit_max) / 2 or (cell - 0.5) / scale
    vim.g.neovide_scale_factor = (best - 0.5) / unit
    cell = best
end

function M.reset()
    vim.g.neovide_scale_factor = 1.0
    cell = nil
end

function M.setup()
    vim.g.neovide_padding_top = PADDING_PX
    vim.g.neovide_padding_bottom = PADDING_PX
    vim.api.nvim_create_autocmd({ "UIEnter", "VimResized" }, {
        group = vim.api.nvim_create_augroup("NeovideZoom", {}),
        callback = vim.schedule_wrap(M.balance),
    })
end

return M
