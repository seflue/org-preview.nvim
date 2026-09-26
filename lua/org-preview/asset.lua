-- Local images for the preview. The page lives at `/`, so a relative
-- `<img src="../x.png">` would resolve against the server, not the file.
-- rewrite() points such sources at `/asset?p=<path>`; serve() answers that
-- route with image files below the asset root and nothing else.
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
local image_headers = { ["Content-Security-Policy"] = "sandbox", ["X-Content-Type-Options"] = "nosniff" }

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

local function rewrite_src(pre, src)
  local path = src:gsub("&#?%w+;", entities)
  path = path:match("^file://(/.*)") or path
  if path == "" or path:match("^%a[%w+.-]*:") or path:match("^//") or path:match("^#") then
    return pre .. src
  end
  return pre .. "/asset?p=" .. encode(path)
end

--- Point image sources that name a local file at the /asset route. Remote
--- URLs, data: URIs and fragments stay as they are.
---@param html string
---@return string
function M.rewrite(html)
  return (
    html:gsub("<img(%s[^>]*)>", function(attrs)
      -- %s before src skips data-src and friends.
      return "<img" .. attrs:gsub('(%ssrc=")([^"]*)', rewrite_src, 1) .. ">"
    end)
  )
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
local inside = M.inside

--- Answer `/asset?<query>` for the note at `file`: `p` is relative to the
--- note's directory (or absolute). Symlinks are resolved before the root
--- check, so a link inside the root cannot point out of it.
---@param file string absolute path of the previewed note
---@param query string raw query string
---@return string|nil body, string|nil ctype, integer|nil status, table<string, string>|nil headers as server.lua handlers return them
function M.serve(file, query)
  local p = query:match("^p=([^&]*)") or query:match("&p=([^&]*)")
  if not p then
    return nil
  end
  p = decode(p)
  local root = M.root(file)
  local wanted =
    vim.fs.normalize(p:sub(1, 1) == "/" and p or (vim.fs.dirname(file) .. "/" .. p), { expand_env = false })
  -- Refuse by name first, so paths outside the root get 403 whether they
  -- exist or not; then again after resolving symlinks.
  if not inside(wanted, vim.fs.normalize(root, { expand_env = false })) then
    return "forbidden", "text/plain", 403, image_headers
  end
  local real, real_root = vim.uv.fs_realpath(wanted), vim.uv.fs_realpath(root)
  if not real or not real_root then
    return nil
  end
  local ctype = mime[(real:match("%.(%w+)$") or ""):lower()]
  if not inside(real, real_root) or not ctype then
    return "forbidden", "text/plain", 403, image_headers
  end
  local stat = vim.uv.fs_stat(real)
  local f = stat and stat.type == "file" and io.open(real, "rb")
  if not f then
    return nil
  end
  local body = f:read("*a")
  f:close()
  return body, ctype, 200, image_headers
end

return M
