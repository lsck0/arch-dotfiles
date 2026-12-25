local ls = require("luasnip")
local s, i, t = ls.snippet, ls.insert_node, ls.text_node

local M = {}

local RULE_WIDE = " " .. string.rep("-", 117)
local RULE_SMALL = " " .. string.rep("-", 57)
local RULE_COLUMNS_MAX = 120
assert(#RULE_SMALL < #RULE_WIDE, "snippet_banner: the small banner is the wide one")

--- `banner` and `smallbanner` section comments in one comment syntax.
---@param open string first line of the comment block
---@param line string prefix of a rule line
---@param mid string prefix of the title line
---@param close string last line of the comment block
function M.create(open, line, mid, close)
    assert(not (open .. line .. mid .. close):find("\n"), "banner: a text node takes one line per string")
    assert(vim.startswith(mid, line), "banner: the title line breaks the comment, " .. mid)
    assert(#line + #RULE_WIDE <= RULE_COLUMNS_MAX, "banner: " .. line .. " pushes the rule past the text width")
    local function banner(trigger, rule)
        return s(trigger, { t({ "", open, line .. rule, mid }), i(1), t({ "", line .. rule, close, "" }) })
    end
    return { banner("banner", RULE_WIDE), banner("smallbanner", RULE_SMALL) }
end

return M
