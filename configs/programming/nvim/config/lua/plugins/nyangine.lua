-- nyangine's checkout plugin owns .nya (filetype, grammar, format, :Nya); its paths are a contract (l-project-agents)
local dir = vim.fn.expand("~/projects/nyangine/tooling/editors/nvim")

return {
    {
        dir = dir,
        name = "nyangine",
        cond = vim.uv.fs_stat(dir) ~= nil,
        lazy = false,
    },
}
