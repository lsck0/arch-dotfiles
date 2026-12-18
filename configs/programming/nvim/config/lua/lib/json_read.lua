--- The decoded JSON file at PATH, or nil when it is absent or not valid JSON.
---@param path string
---@return any
return function(path)
    local fd = io.open(path, "r")
    if not fd then
        return nil
    end
    local ok, value = pcall(vim.json.decode, fd:read("*a"))
    fd:close()
    return ok and value or nil
end
