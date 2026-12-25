-- `:G worktree add` that follows the repo's worktree layout (as wtree.nu).

local M = {}

-- not stdpath("data"), which is nvim's own subdir of it
local WORKTREE_HOME = vim.fs.joinpath(vim.env.XDG_DATA_HOME or vim.fs.normalize("~/.local/share"), "worktrees")
-- free in telescope's prompt: C-n is its next-item key
local CREATE_KEY = "<C-b>"

local function git_root()
    local name = vim.api.nvim_buf_get_name(0)
    local start = name ~= "" and name or vim.uv.cwd()
    return vim.fs.root(start, ".git") or vim.uv.cwd()
end

---@param args string[]
---@return string? stdout nil when git failed
---@return string stderr
local function git(args)
    assert(args[1] ~= "git", "git: takes the arguments, not the program")
    assert(args[1]:match("^%l[%l-]*$"), "git: starts with the subcommand, not " .. args[1])
    local cmd = vim.list_extend({ "git" }, args)
    local res = vim.system(cmd, { text = true, cwd = git_root() }):wait()
    assert(res.stdout, "git: a quiet command's empty output is its success, nil is failure")
    return res.code == 0 and res.stdout or nil, res.stderr or ""
end

---@return { path: string, branch: string?, bare: boolean }[]?
local function worktrees()
    local out, err = git({ "worktree", "list", "--porcelain" })
    if not out then
        vim.notify("worktree: " .. vim.trim(err), vim.log.levels.ERROR)
        return nil
    end
    local list = {}
    for line in out:gmatch("[^\n]+") do
        local path = line:match("^worktree (.+)$")
        if path then
            table.insert(list, { path = path, bare = false })
        elseif line == "bare" then
            assert(#list == 1, "worktrees: only the main one can be bare")
            list[#list].bare = true
        elseif line:match("^branch refs/heads/") then
            assert(not list[#list].branch, "worktrees: two branches in " .. tostring(list[#list].path))
            list[#list].branch = line:match("^branch refs/heads/(.+)$")
        end
    end
    return list
end

---@param list { path: string, bare: boolean }[]
---@param slug string
---@return string
local function dir_for(list, slug)
    assert(#list > 0, "dir_for: git lists the main worktree first")
    assert(slug ~= "", "dir_for: an empty slug is the worktrees' own dir")
    assert(not slug:find("/", 1, true), "dir_for: a slug is one path part, not " .. slug)
    local count, best = {}, nil
    for i = 2, #list do
        local parent = vim.fs.dirname(list[i].path)
        count[parent] = (count[parent] or 0) + 1
        if not best or count[parent] > count[best] or (count[parent] == count[best] and #parent < #best) then
            best = parent
        end
    end
    assert((best ~= nil) == (#list > 1), "dir_for: linked worktrees decide the layout, and only they")
    if best then
        return vim.fs.joinpath(best, slug)
    end

    local main = list[1].path
    if not list[1].bare then
        return vim.fs.joinpath(WORKTREE_HOME, vim.fs.basename(main), slug)
    end
    if vim.fs.basename(main) == ".bare" then
        return vim.fs.joinpath(vim.fs.dirname(main), "branches", slug)
    end
    return vim.fs.joinpath(main, slug)
end

---@param branch string
function M.add(branch)
    assert(branch ~= "", "add: no branch")
    local list = worktrees()
    if not list then
        return
    end
    for _, tree in ipairs(list) do
        if tree.branch == branch then
            assert(not tree.bare, "add: a bare repository has no files to open")
            return require("lib.projects").open(tree.path)
        end
    end

    local slug = branch:gsub("/", "-")
    local dir = dir_for(list, slug)
    assert(vim.fs.basename(dir) == slug, "add: " .. dir .. " does not name " .. slug)
    local args = { "worktree", "add", "-b", branch, dir }
    if git({ "show-ref", "--verify", "--quiet", "refs/heads/" .. branch }) then
        args = { "worktree", "add", dir, branch }
    elseif git({ "show-ref", "--verify", "--quiet", "refs/remotes/origin/" .. branch }) then
        args = { "worktree", "add", "--track", "-b", branch, dir, "origin/" .. branch }
    end
    assert(vim.tbl_contains(args, dir), "add: git would pick the dir itself")
    local out, err = git(args)
    if not out then
        vim.notify("worktree: " .. vim.trim(err), vim.log.levels.ERROR)
        return
    end
    vim.notify("worktree: " .. vim.fn.fnamemodify(dir, ":~"))
    require("lib.projects").open(dir)
end

function M.pick_branch()
    local out = git({ "for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes/origin" })
    if not out then
        return vim.notify("worktree: not a git repo", vim.log.levels.ERROR)
    end
    local seen, items = {}, {}
    for ref in out:gmatch("[^\n]+") do
        local branch = ref:match("^refs/heads/(.+)$") or ref:match("^refs/remotes/origin/(.+)$")
        if branch and branch ~= "HEAD" and not seen[branch] then
            seen[branch] = true
            table.insert(items, { display = branch, value = branch })
        end
    end
    assert(#items == vim.tbl_count(seen), "pick_branch: a branch is listed twice")
    -- Enter takes the fuzzy match, so a new name that matches an existing branch is created on its own key
    local title = "Worktree branch (" .. CREATE_KEY .. " creates the typed name)"
    require("lib.pick").telescope(title, items, function(branch)
        if branch then
            M.add(branch)
        end
    end, {
        key = CREATE_KEY,
        fn = function(name)
            if name == "" then
                return vim.notify("worktree: type the new branch name", vim.log.levels.WARN)
            end
            M.add(name)
        end,
    })
end

function M.pick()
    local list = worktrees()
    if not list then
        return
    end
    local items = {}
    for _, tree in ipairs(list) do
        if not tree.bare then
            local display = (tree.branch or "detached") .. "  " .. vim.fn.fnamemodify(tree.path, ":~")
            table.insert(items, { display = display, value = tree.path })
        end
    end
    assert(#items + 1 >= #list, ("pick: %d of %d worktrees listed"):format(#items, #list))
    require("lib.pick").telescope("Worktrees", items, function(path)
        if path then
            require("lib.projects").open(path)
        end
    end)
end

return M
