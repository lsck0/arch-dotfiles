local M = {}

-- the tail of a failed GenerateClangDatabase run that the notification shows
local FAILURE_TAIL_CHARS = 2000
-- the project roots whose compile_commands.json was checked this session
local checked_roots = {}

local function is_uproject(name)
    return name:match("%.uproject$") ~= nil
end

local function uproject(path)
    return vim.fs.find(is_uproject, { path = path, upward = true, limit = 1 })[1]
end

local function project_root(path)
    local file = uproject(path)
    return file and vim.fs.dirname(file)
end

-- the engine checkouts in search order, shared with clangd's --query-driver (plugins/lsp.lua)
function M.engine_dirs()
    local data = vim.env.XDG_DATA_HOME or (vim.env.HOME .. "/.local/share")
    -- no nil slot: an unset $UE_ROOT first would end ipairs before it looks at any dir
    local dirs = { data .. "/unreal-engine" }
    if vim.env.UE_ROOT then
        table.insert(dirs, 1, vim.env.UE_ROOT)
    end
    return dirs
end

local function engine_root()
    for _, dir in ipairs(M.engine_dirs()) do
        if vim.uv.fs_stat(dir .. "/Engine/Build/BatchFiles/Linux/Build.sh") then
            return dir
        end
    end
end

local function editor_target(root)
    local target = vim.fs.find(function(name)
        return name:match("Editor%.Target%.cs$") ~= nil
    end, { path = root .. "/Source", limit = 1 })[1]
    if target then
        return (vim.fs.basename(target):gsub("%.Target%.cs$", ""))
    end
    return vim.fs.basename(uproject(root)):gsub("%.uproject$", "") .. "Editor"
end

local function mtime(path)
    local stat = vim.uv.fs_stat(path)
    return stat and stat.mtime.sec or 0
end

-- generated and vendored trees hold no build inputs, and walking them costs hundreds of thousands of entries
local STALE_SKIP = { Intermediate = true, Saved = true, Binaries = true, DerivedDataCache = true, [".git"] = true }

local function stale(root)
    local db = mtime(root .. "/compile_commands.json")
    if db == 0 then
        return true
    end
    for name, kind in
        vim.fs.dir(root, {
            depth = math.huge,
            skip = function(dir)
                return not STALE_SKIP[vim.fs.basename(dir)]
            end,
        })
    do
        if
            kind == "file"
            and (name:match("%.Build%.cs$") or name:match("%.Target%.cs$") or name:match("%.uproject$"))
            and mtime(root .. "/" .. name) > db
        then
            return true
        end
    end
    return false
end

local function git_exclude(root)
    local res = vim.system({ "git", "-C", root, "rev-parse", "--git-path", "info/exclude" }, { text = true }):wait()
    if res.code ~= 0 then
        return
    end
    local exclude = vim.trim(res.stdout)
    if not exclude:match("^/") then
        exclude = root .. "/" .. exclude
    end
    local text = table.concat(vim.fn.filereadable(exclude) == 1 and vim.fn.readfile(exclude) or {}, "\n")
    local add = {}
    for _, pattern in ipairs({ "/compile_commands.json", "/.cache/" }) do
        if not text:find(pattern, 1, true) then
            table.insert(add, pattern)
        end
    end
    if #add > 0 then
        vim.fn.mkdir(vim.fs.dirname(exclude), "p")
        vim.fn.writefile(add, exclude, "a")
    end
end

local function restart_clangd()
    vim.lsp.enable("clangd", false)
    vim.lsp.enable("clangd", true)
end

local function ubt(root, extra, on_exit)
    local engine = engine_root()
    if not engine then
        vim.notify("unreal: no engine (set $UE_ROOT)", vim.log.levels.ERROR)
        return
    end
    local cmd = {
        engine .. "/Engine/Build/BatchFiles/Linux/Build.sh",
        editor_target(root),
        "Linux",
        "Development",
        "-Project=" .. uproject(root),
    }
    vim.list_extend(cmd, extra)
    vim.system(cmd, { text = true, cwd = root }, vim.schedule_wrap(on_exit))
end

function M.clangdb(root)
    vim.notify("unreal: generating compile_commands.json")
    ubt(root, { "-mode=GenerateClangDatabase", "-OutputDir=" .. root }, function(res)
        if res.code ~= 0 then
            vim.notify(
                "unreal: GenerateClangDatabase failed\n" .. (res.stdout or ""):sub(-FAILURE_TAIL_CHARS),
                vim.log.levels.ERROR
            )
            return
        end
        git_exclude(root)
        restart_clangd()
        vim.notify("unreal: compile_commands.json ready")
    end)
end

function M.build(root)
    vim.notify("unreal: building " .. editor_target(root))
    ubt(root, {}, function(res)
        local lines = vim.split((res.stdout or "") .. (res.stderr or ""), "\n")
        vim.fn.setqflist({}, " ", { title = "UnrealBuildTool", lines = lines, efm = "%f:%l:%c: %t%*[^:]: %m,%-G%.%#" })
        if res.code == 0 then
            vim.notify("unreal: build succeeded")
        else
            vim.notify("unreal: build failed", vim.log.levels.ERROR)
            vim.cmd("copen")
        end
    end)
end

function M.editor(root)
    if vim.fn.executable("unreal-editor") == 0 then
        vim.notify("unreal: no unreal-editor launcher", vim.log.levels.ERROR)
        return
    end
    vim.system({ "unreal-editor", uproject(root) }, { detach = true })
end

local function attach(path, buf)
    local root = project_root(path)
    if not root then
        return
    end
    if not checked_roots[root] then
        checked_roots[root] = true
        if stale(root) then
            M.clangdb(root)
        end
    end
    local function map(lhs, fn, desc)
        vim.keymap.set("n", lhs, function()
            fn(root)
        end, { buffer = buf, desc = desc })
    end
    map("<leader>Ub", M.build, "Unreal: build editor target")
    map("<leader>Ue", M.editor, "Unreal: open editor")
    map("<leader>Ug", M.clangdb, "Unreal: regenerate compile_commands.json")
    pcall(function()
        require("which-key").add({ { "<leader>U", group = "unreal", buffer = buf } })
    end)
end

function M.setup()
    local group = vim.api.nvim_create_augroup("unreal", { clear = true })
    vim.api.nvim_create_autocmd("BufEnter", {
        group = group,
        -- once per buffer: the upward .uproject search lists every parent dir, too much for each window switch
        callback = function(args)
            if vim.bo[args.buf].buftype ~= "" or vim.b[args.buf].unreal_checked then
                return
            end
            vim.b[args.buf].unreal_checked = true
            local name = vim.api.nvim_buf_get_name(args.buf)
            attach(name ~= "" and vim.fs.dirname(name) or vim.fn.getcwd(), args.buf)
        end,
    })
    vim.api.nvim_create_autocmd("BufWritePost", {
        group = group,
        pattern = { "*.Build.cs", "*.Target.cs", "*.uproject" },
        callback = function(args)
            local root = project_root(vim.fs.dirname(vim.api.nvim_buf_get_name(args.buf)))
            if root then
                M.clangdb(root)
            end
        end,
    })
end

return M
