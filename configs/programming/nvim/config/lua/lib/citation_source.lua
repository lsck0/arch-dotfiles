--- blink.cmp cite keys; in tex only Zotero's, texlab covers the project's .bib.

local citation = require("lib.citation")

local source = {}
assert(citation.ZOTERO_BIB, "citation_source: a tex buffer's keys are filtered by it")
-- every trigger character opens a completion that in_cite accepts
assert(citation.in_cite("\\cite{", "tex"), "citation_source: { triggers outside a cite")
assert(citation.in_cite("\\cite{a,", "tex"), "citation_source: , triggers outside a cite")
assert(citation.in_cite("see @", "markdown"), "citation_source: @ triggers outside a cite")
assert(not citation.in_cite("\\cite{a}", "tex"), "citation_source: a closed cite still completes")

function source.new()
    return setmetatable({}, { __index = source })
end

function source:enabled()
    local filetype = vim.bo.filetype
    return citation.TEX_FILETYPES[filetype] or citation.MARKDOWN_FILETYPES[filetype] or false
end

function source:get_trigger_characters()
    return { "{", ",", "@" }
end

function source:get_completions(ctx, callback)
    assert(vim.api.nvim_buf_is_valid(ctx.bufnr), "get_completions: no buffer " .. ctx.bufnr)
    assert(ctx.cursor[2] <= #ctx.line, ("get_completions: column %d is past the line"):format(ctx.cursor[2]))
    local filetype = vim.bo[ctx.bufnr].filetype
    if not citation.in_cite(ctx.line:sub(1, ctx.cursor[2]), filetype) then
        callback({ items = {}, is_incomplete_forward = false, is_incomplete_backward = false })
        return
    end
    local zotero_only = citation.TEX_FILETYPES[filetype]
    local kind = require("blink.cmp.types").CompletionItemKind.Reference
    assert(kind, "get_completions: blink has no Reference kind")
    local items = {}
    for _, entry in ipairs(citation.entries(ctx.bufnr)) do
        if not zotero_only or entry.file == citation.ZOTERO_BIB then
            items[#items + 1] = {
                label = entry.key,
                kind = kind,
                insertText = entry.key,
                filterText = entry.key .. " " .. entry.author .. " " .. entry.title,
                labelDetails = { description = entry.author .. " " .. entry.year },
                documentation = {
                    kind = "markdown",
                    value = string.format("**%s**\n\n%s, %s", entry.title, entry.author, entry.year),
                },
            }
        end
    end
    callback({ items = items, is_incomplete_forward = false, is_incomplete_backward = false })
end

return source
