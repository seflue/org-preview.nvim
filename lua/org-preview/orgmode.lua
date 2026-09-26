-- id: links, resolved by the editor's Org layer: nvim-orgmode's file index
-- (require('orgmode').files), the index its own id: links search.
--
-- Only the two property queries are used. Following the link through
-- nvim-orgmode (orgmode.links:follow) would also work, but it tries every
-- registered link type in turn, user-defined sources included, and edits
-- the file through a command line built from the file name. The queries
-- only read, and org-preview makes the jump itself.
--
-- Another editor layer (e.g. for Emacs) would provide the same find_id.
local M = {}

--- File and line of the heading or file whose ID property is `id`.
---@param id string
---@return string|nil file, integer|string line or error
function M.find_id(id)
  local ok, org = pcall(require, "orgmode")
  if not ok or type(org) ~= "table" then
    return nil, "id: links need nvim-orgmode"
  end
  local found, files, headlines = pcall(function()
    return org.files:find_files_with_property("id", id), org.files:find_headlines_with_property("id", id)
  end)
  if not found then
    return nil, "nvim-orgmode could not look up the id: " .. tostring(files)
  end
  if #files + #headlines > 1 then
    return nil, "id is not unique: " .. id
  end
  if files[1] then
    return files[1].filename, 1
  end
  if headlines[1] then
    return headlines[1].file.filename, headlines[1]:get_range().start_line
  end
  return nil, "id not found: " .. id
end

return M
