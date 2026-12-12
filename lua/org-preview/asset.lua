-- Local images for the preview. The page lives at `/`, so a relative
-- `<img src="../x.png">` would resolve against the server, not the file.
-- rewrite() points such sources at `/asset?p=<path>` and names the paths it
-- rewrote; serve() answers that route with those image files and nothing
-- else. The file decides what is served, wherever it lies: the page runs no
-- script from the file (page.csp), so what it links only reaches the page.
local M = {}

local mime = {
  apng = "image/apng",
  avif = "image/avif",
  bmp = "image/bmp",
  gif = "image/gif",
  ico = "image/x-icon",
  jpeg = "image/jpeg",
  jpg = "image/jpeg",
  png = "image/png",
  svg = "image/svg+xml",
  webp = "image/webp",
}

-- An SVG opened as a page (not through <img>) runs its scripts in the
-- preview origin, where they could read /events. The sandbox gives such a
-- page an opaque origin and no scripts; <img> rendering is unaffected.
-- nosniff keeps browsers from reading any /asset answer as another type.
M.image_headers = { ["Content-Security-Policy"] = "sandbox", ["X-Content-Type-Options"] = "nosniff" }

local entities = { ["&amp;"] = "&", ["&lt;"] = "<", ["&gt;"] = ">", ["&quot;"] = '"', ["&#39;"] = "'" }

local function encode(s)
  return (s:gsub("[^%w%-._~/]", function(ch)
    return ("%%%02X"):format(ch:byte())
  end))
end

local function decode(s)
  return (s:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

-- Absolute path a source names, relative ones taken from dir.
local function absolute(path, dir)
  return vim.fs.normalize(path:sub(1, 1) == "/" and path or (dir .. "/" .. path), { expand_env = false })
end

--- Point image sources that name a local file at the /asset route. Remote
--- URLs, data: URIs and fragments stay as they are. The linked paths are
--- absolute, so they only match requests for the file they were made for.
---@param html string
---@param dir string directory of the rendered file
---@return string html, table<string, true> linked absolute paths
function M.rewrite(html, dir)
  local linked = {}
  local function rewrite_src(pre, src)
    local path = src:gsub("&#?%w+;", entities)
    path = path:match("^file://(/.*)") or path
    if path == "" or path:match("^%a[%w+.-]*:") or path:match("^//") or path:match("^#") then
      return pre .. src
    end
    linked[absolute(path, dir)] = true
    return pre .. "/asset?p=" .. encode(path)
  end
  html = html:gsub("<img(%s[^>]*)>", function(attrs)
    -- %s before src skips data-src and friends.
    return "<img" .. attrs:gsub('(%ssrc=")([^"]*)', rewrite_src, 1) .. ">"
  end)
  return html, linked
end

--- Project root of a file: its git root, else its directory.
---@param file string absolute path
---@return string
function M.root(file)
  return vim.fs.root(file, ".git") or vim.fs.dirname(file)
end

--- Whether path is root or lies below it; both normalized.
---@param path string
---@param root string
---@return boolean
function M.inside(path, root)
  return path == root or path:sub(1, #root + 1) == root .. "/"
end

--- Answer `/asset?<query>` for the note at `file`: `p` is relative to the
--- note's directory (or absolute) and must name one of the paths `linked`
--- from the current page. The type check runs on the resolved path, so a
--- linked symlink to a non-image is refused.
---@param file string absolute path of the previewed note
---@param query string raw query string
---@param linked table<string, true> paths from rewrite()
---@return string|nil body, string|nil ctype, integer|nil status, table<string, string>|nil headers as server.lua handlers return them
function M.serve(file, query, linked)
  local p = query:match("^p=([^&]*)") or query:match("&p=([^&]*)")
  if not p then
    return nil
  end
  local wanted = absolute(decode(p), vim.fs.dirname(file))
  -- Refuse by name first, so unlinked paths get 403 whether they exist or not.
  if not linked[wanted] then
    return "forbidden", "text/plain", 403, M.image_headers
  end
  local real = vim.uv.fs_realpath(wanted)
  if not real then
    return nil
  end
  local ctype = mime[(real:match("%.(%w+)$") or ""):lower()]
  if not ctype then
    return "forbidden", "text/plain", 403, M.image_headers
  end
  local stat = vim.uv.fs_stat(real)
  local f = stat and stat.type == "file" and io.open(real, "rb")
  if not f then
    return nil
  end
  local body = f:read("*a")
  f:close()
  return body, ctype, 200, M.image_headers
end

return M
