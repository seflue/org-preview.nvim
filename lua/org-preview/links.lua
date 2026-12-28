-- Org link targets clicked in the preview. parse() is the allowlist: it
-- turns a raw target into a link Neovim may follow, or refuses it. Nothing
-- here runs a command; find() and resolve_path() only read.
--
-- Allowed:
--   file:<path>[::<search>]   a file below the linking file's project root
--   *<heading> / #<custom-id> search in the linking file (file link, no path)
--   id:<id>                   resolved by the editor (see orgmode.lua)
-- Searches: *heading, #custom-id, a line number, or text (a <<target>>,
-- then a heading title, then the first occurrence).
local asset = require("org-preview.asset")
local outline = require("org-preview.outline")

local M = {}

local max_target = 1024

---@class OrgPreviewLink
---@field kind "file"|"id"
---@field path string|nil file link: path as written; nil = the linking file
---@field search string|nil file link: what to jump to inside the file
---@field id string|nil id link

--- Accept an allowed link target, or refuse it with a reason.
---@param target any
---@return OrgPreviewLink|nil link, string|nil err
function M.parse(target)
  if type(target) ~= "string" or #target > max_target or target:find("%c") then
    return nil, "invalid link target"
  end
  local id = target:match("^id:(.+)$")
  if id then
    return { kind = "id", id = id }
  end
  if target:match("^[*#].") then
    return { kind = "file", search = target }
  end
  local rest = target:match("^file:(.+)$")
  if rest then
    local path, search = rest:match("^(.-)::(.*)$")
    if not path then
      return { kind = "file", path = rest }
    end
    if path ~= "" then
      return { kind = "file", path = path, search = search ~= "" and search or nil }
    end
  end
  local scheme = target:match("^(%a[%w+.-]*):")
  return nil, ("link type not allowed: %s"):format(scheme or target:sub(1, 40))
end

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function find_heading(lines, wanted, filetype)
  for _, h in ipairs(outline.all(lines, filetype)) do
    -- A leading all-caps word is taken as a TODO keyword when it is not
    -- part of the wanted title.
    if h.title ~= "" and (h.title == wanted or h.title:gsub("^%u+%s+", "", 1) == wanted) then
      return h.line
    end
  end
end

--- Line of `search` in `lines`, 1-based.
---@param lines string[]
---@param search string
---@param filetype string|nil "org" (default) or "markdown", for headings
---@return integer|nil line, string|nil err
function M.find(lines, search, filetype)
  filetype = filetype or "org"
  local heading = search:match("^%*(.+)$")
  if heading then
    local line = find_heading(lines, trim(heading), filetype)
    if line then
      return line
    end
    return nil, "heading not found: " .. heading
  end
  local custom_id = search:match("^#(.+)$")
  if custom_id then
    local wanted = custom_id:lower()
    local found
    outline.each_outside_blocks(lines, function(i, line)
      local value = line:match("^%s*:[Cc][Uu][Ss][Tt][Oo][Mm]_[Ii][Dd]:%s*(.-)%s*$")
      if not found and value and value:lower() == wanted then
        found = i
      end
    end)
    if not found then
      return nil, "custom id not found: " .. custom_id
    end
    -- The property sits in the drawer below its heading.
    local all = outline.all(lines, "org")
    local owner = all[outline.index_at(all, found)]
    return owner and owner.line or found
  end
  local n = tonumber(search:match("^%d+$"))
  if n then
    return math.max(1, math.min(n, #lines))
  end
  local target = "<<" .. search .. ">>"
  for i, line in ipairs(lines) do
    if line:find(target, 1, true) then
      return i
    end
  end
  local line = find_heading(lines, search, filetype)
  if line then
    return line
  end
  local wanted = search:lower()
  for i, l in ipairs(lines) do
    if l:lower():find(wanted, 1, true) then
      return i
    end
  end
  return nil, "text not found: " .. search
end

--- Absolute path of a file link's target. It must be an existing regular
--- file below the project root of `from` (its git root, else its
--- directory); symlinks are resolved first.
---@param path string as written in the link
---@param from string absolute path of the linking file, "" if unnamed
---@return string|nil path, string|nil err
function M.resolve_path(path, from)
  if from == "" then
    return nil, "the previewed buffer has no file"
  end
  local wanted = vim.fs.normalize(path, { expand_env = false })
  if wanted:sub(1, 1) ~= "/" then
    wanted = vim.fs.dirname(from) .. "/" .. wanted
  end
  local real, root = vim.uv.fs_realpath(wanted), vim.uv.fs_realpath(asset.root(from))
  if not real or not root then
    return nil, "file not found: " .. path
  end
  if not asset.inside(real, root) then
    return nil, "outside the project root: " .. path
  end
  local stat = vim.uv.fs_stat(real)
  if not stat or stat.type ~= "file" then
    return nil, "not a file: " .. path
  end
  -- Binary files (PDF, images) would open as a garbled buffer that the
  -- preview then follows. A NUL byte early on marks them, as for git.
  local f = io.open(real, "rb")
  local head = f and f:read(8000) or ""
  if f then
    f:close()
  end
  if head:find("\0", 1, true) then
    return nil, "not a text file: " .. path
  end
  return real
end

return M
