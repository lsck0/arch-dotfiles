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
    assert(what == "clients" or what == "monitors", "neovide_zoom: only reads, never " .. what)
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
    assert(height % 1 == 0, "cell_measure: takes whole pixels, not " .. height)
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
    assert(unit_min < unit_max, ("cell_measure: no unit between %f and %f"):format(unit_min, unit_max))
    assert(most % 1 == 0, "cell_measure: neovide draws whole pixel rows, not " .. most)
    return most
end

local function rest(height, row)
    assert(row % 1 == 0, "rest: a row is whole pixels, not " .. row)
    return (height - 2 * PADDING_PX) % row
end

-- Splits what the rows leave of the window above and below them.
function M.balance()
    local height = window_height()
    if not height then
        return
    end
    cell = cell_measure(height)
    -- a window lower than its padding holds no row to balance
    if cell < 1 then
        return
    end
    local left = rest(height, cell)
    vim.g.neovide_padding_top = PADDING_PX + math.floor(left / 2)
    vim.g.neovide_padding_bottom = PADDING_PX + math.ceil(left / 2)
    local above, below = vim.g.neovide_padding_top, vim.g.neovide_padding_bottom
    assert(above + below == 2 * PADDING_PX + left, ("balance: %d and %d do not split %d"):format(above, below, left))
    assert(above <= below, "balance: the odd pixel goes below")
end

-- One step by factor, to the row height near it that leaves the least of the window empty.
function M.step(factor)
    assert(factor > 0, "step: no scale by " .. factor)
    assert(math.abs(factor - 1) > SNAP, "step: a step inside the snap range could stay where it is, " .. factor)
    local scale = vim.g.neovide_scale_factor
    assert(scale > 0, "step: neovide's scale is " .. scale)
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
    assert((best > cell) == (factor > 1), ("step: from %d to %d by %f"):format(cell, best, factor))
    local unit = unit_min and unit_min > 0 and (unit_min + unit_max) / 2 or (cell - 0.5) / scale
    vim.g.neovide_scale_factor = (best - 0.5) / unit
    local landed = math.ceil(unit * vim.g.neovide_scale_factor)
    assert(landed == best, ("step: the new scale draws rows of %d, not %d"):format(landed, best))
    cell = best
end

function M.reset()
    assert(vim.g.neovide, "reset: only neovide has a scale")
    vim.g.neovide_scale_factor = 1.0
    cell = nil
end

function M.setup()
    assert(vim.g.neovide, "setup: only neovide reads the paddings")
    assert(cell == nil, "setup: runs before the first measurement")
    assert(vim.g.neovide_scale_factor, "setup: options.lua sets the scale the steps start from")
    vim.g.neovide_padding_top = PADDING_PX
    vim.g.neovide_padding_bottom = PADDING_PX
    vim.api.nvim_create_autocmd({ "UIEnter", "VimResized" }, {
        group = vim.api.nvim_create_augroup("NeovideZoom", {}),
        callback = vim.schedule_wrap(M.balance),
    })
end

return M
