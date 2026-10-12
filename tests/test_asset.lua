local eq = MiniTest.expect.equality
local asset = require("org-preview.asset")

local T = MiniTest.new_set()

local PNG = "\137PNG\26\n\0\0\0IHDR"

local function write_bytes(path, data)
  local f = assert(io.open(path, "wb"))
  f:write(data)
  f:close()
end

-- parent/ without a git repo: the note in docs/, images in a sibling folder.
local function sibling_tree()
  local base = vim.fn.tempname()
  vim.fn.mkdir(base .. "/docs", "p")
  vim.fn.mkdir(base .. "/images", "p")
  write_bytes(base .. "/images/x.png", PNG .. "x")
  write_bytes(base .. "/docs/here.png", PNG .. "here")
  write_bytes(base .. "/images/notes.txt", "text")
  return base, base .. "/docs/note.org"
end

T["rewrite names the local images the page links"] = function()
  local html, linked = asset.rewrite(
    '<img src="../images/x.png"> <img src="https://x.org/a.png"> <img src="a&amp;b.png"> <img src="/abs/y.png">',
    "/p/docs"
  )
  eq(
    html,
    '<img src="/asset?p=../images/x.png"> <img src="https://x.org/a.png"> <img src="/asset?p=a%26b.png"> <img src="/asset?p=/abs/y.png">'
  )
  eq(linked, { ["/p/images/x.png"] = true, ["/p/docs/a&b.png"] = true, ["/abs/y.png"] = true })
end

T["a linked image in a sibling folder is served"] = function()
  local base, note = sibling_tree()
  local _, linked = asset.rewrite('<img src="../images/x.png">', base .. "/docs")
  local body, ctype, status = asset.serve(note, "p=../images/x.png", linked)
  vim.fn.delete(base, "rf")
  eq({ body, ctype, status }, { PNG .. "x", "image/png", 200 })
end

T["an image the page does not link is refused, even next to the note"] = function()
  local base, note = sibling_tree()
  local _, linked = asset.rewrite('<img src="../images/x.png">', base .. "/docs")
  local _, _, status = asset.serve(note, "p=here.png", linked)
  vim.fn.delete(base, "rf")
  eq(status, 403)
end

T["a linked file that is no image is refused"] = function()
  local base, note = sibling_tree()
  local _, linked = asset.rewrite('<img src="../images/notes.txt">', base .. "/docs")
  local _, _, status = asset.serve(note, "p=../images/notes.txt", linked)
  vim.fn.delete(base, "rf")
  eq(status, 403)
end

T["links of another file's page do not resolve against this file"] = function()
  local base, note = sibling_tree()
  vim.fn.mkdir(base .. "/other/sub", "p")
  local _, linked = asset.rewrite('<img src="../images/x.png">', base .. "/other/sub")
  local _, _, status = asset.serve(note, "p=../images/x.png", linked)
  vim.fn.delete(base, "rf")
  eq(status, 403)
end

return T
