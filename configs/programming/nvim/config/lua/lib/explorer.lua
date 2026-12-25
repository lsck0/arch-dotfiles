-- The sidebar file tree (neo-tree): opened on a directory after a tcd, so the tree and the tab share one root.

local M = {}

local function command(args)
    assert(args.source == "filesystem", "explorer: the sidebar shows files, not " .. args.source)
    assert(args.position == "left", "explorer: a second place would open a second tree, " .. args.position)
    assert(args.toggle or args.action == "show", "explorer: any other action takes the focus")
    assert(not (args.toggle and args.action), "explorer: a toggle picks its own action")
    require("neo-tree.command").execute(args)
end

-- Shows the tree for dir (else the cwd) beside the current window, keeping focus where it is.
---@param dir? string
function M.open(dir)
    assert(dir ~= "", "explorer: tcd without a dir goes home")
    dir = dir and vim.fs.normalize(dir) or vim.uv.cwd()
    assert(dir == vim.fs.normalize(dir), "explorer: the tab's root would not match the tree's, " .. dir)
    pcall(vim.cmd.tcd, vim.fn.fnameescape(dir))
    command({ action = "show", source = "filesystem", position = "left", dir = dir })
end

function M.toggle()
    command({ toggle = true, source = "filesystem", position = "left", dir = vim.uv.cwd() })
end

return M
