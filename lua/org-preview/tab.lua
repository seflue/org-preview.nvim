-- What tells the browser tabs of several projects apart: the title and the
-- icon. The icon is drawn from the project's name, or taken from a file in
-- the project root.
local asset = require("org-preview.asset")
local page = require("org-preview.page")

local M = {}

local own_icon = ".org-preview.svg"
local max_size = 256 * 1024

--- Up to two letters for a project: the first ones of its first two words,
--- or the first two of its only word.
local function letters(project)
  local found = vim.fn.split(project, "\\v[[:punct:][:space:]]+")
  local first, second = found[1] or "?", found[2]
  local text = second and vim.fn.strcharpart(first, 0, 1) .. vim.fn.strcharpart(second, 0, 1)
    or vim.fn.strcharpart(first, 0, 2)
  return vim.fn.toupper(text)
end

--- An icon with the project's letters on a colour that follows from its name.
--- All colours have the same lightness, so white letters stay readable.
---@param project string
---@return string svg
function M.generated(project)
  local hue = tonumber(vim.fn.sha256(project):sub(1, 6), 16) % 360
  return table.concat({
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32">',
    ('<rect width="32" height="32" rx="7" style="fill:oklch(0.5 0.14 %d)"/>'):format(hue),
    '<text x="16" y="22" text-anchor="middle" font-family="sans-serif" font-weight="700" font-size="16.5" fill="#fff">',
    page.escape(letters(project)),
    "</text></svg>",
  })
end

--- The project's own icon, or nil when there is none that can be shown.
local function own(root)
  local path = vim.fs.joinpath(root, own_icon)
  local stat = vim.uv.fs_stat(path)
  if not stat or stat.type ~= "file" then
    return nil
  end
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  -- Not all files tell their size, and a foreign repository can link to any.
  local svg = f:read(max_size + 1) or ""
  f:close()
  return #svg <= max_size and svg:find("<svg", 1, true) and svg or nil
end

-- The URL holds a hash of the icon, so the browser never shows an old one.
local function with_icon(title, svg)
  return { title = title, icon = ("/icon/%s.svg"):format(vim.fn.sha256(svg):sub(1, 16)), svg = svg }
end

---@class OrgPreviewTab
---@field title string
---@field icon string URL path of the icon
---@field svg string the icon itself

--- Title and icon for the tab that shows `file`.
---@param file string absolute path
---@return OrgPreviewTab
function M.of(file)
  local root = asset.root(file)
  local project = vim.fs.basename(root)
  return with_icon(vim.fs.basename(file) .. " · " .. project, own(root) or M.generated(project))
end

--- The same for a buffer without a file, which belongs to no project.
---@param title string
---@return OrgPreviewTab
function M.unnamed(title)
  return with_icon(title, M.generated("org preview"))
end

return M
