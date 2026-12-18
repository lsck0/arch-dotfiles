-- programming/nvim's options as its mod.nu renders them; the file exists only once one differs from its default
local DEFAULTS = { spell_languages = { "en" }, dictation_language = "en" }

local options = vim.deepcopy(DEFAULTS)
local read = require("lib.json_read")(vim.fn.stdpath("data") .. "/dot-options.json")

for key, value in pairs(type(read) == "table" and read or {}) do
    if type(value) == type(DEFAULTS[key]) then
        options[key] = value
    end
end

return options
