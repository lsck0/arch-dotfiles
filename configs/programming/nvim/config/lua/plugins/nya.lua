-- the nya language's plugin, in place from its checkout: filetype nya, the parser :Nya parser builds, its lsp
local dir = vim.fn.expand("~/projects/project-nya/editors/nvim")

return { { dir = dir, name = "nya", cond = vim.uv.fs_stat(dir) ~= nil, lazy = false } }
