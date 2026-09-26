local H = require("tests.helpers")
local eq = MiniTest.expect.equality
local child = H.new_child()
local PORT = 5612
local URL = "http://127.0.0.1:" .. PORT .. "/"

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      -- MiniTest.skip only takes effect inside pre_case or the case itself.
      if vim.fn.executable("pandoc") == 0 then
        MiniTest.skip("pandoc not installed")
      end
      H.restart(child)
      child.cmd("runtime plugin/org-preview.lua")
      child.lua(([[
        require('org-preview').setup({ open = false, port = %d, debounce_ms = 50 })
        vim.api.nvim_buf_set_lines(0, 0, -1, false, { '* First heading', 'Some text.' })
      ]]):format(PORT))
    end,
    post_case = function()
      child.lua("require('org-preview').stop()")
    end,
    post_once = child.stop,
  },
})

T["checkhealth runs without error"] = function()
  child.cmd("checkhealth org-preview")
  local text = table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  eq(text:find("org-preview", 1, true) ~= nil, true)
  eq(text:find("ERROR", 1, true), nil)
end

T["user commands exist"] = function()
  eq(child.fn.exists(":OrgPreview"), 2)
  eq(child.fn.exists(":OrgPreviewStop"), 2)
end

T[":OrgPreview serves the rendered buffer"] = function()
  child.cmd("OrgPreview")
  local body, code
  vim.wait(3000, function()
    body, code = H.get(URL)
    return code == 200 and body:find("First heading", 1, true) ~= nil
  end)
  eq(code, 200)
  eq(body:find("<h1[^>]*>First heading") ~= nil, true)
  eq(body:find("water.css", 1, true) ~= nil, true)
  eq(body:find('<nav id="TOC"', 1, true) ~= nil, true)
  eq(body:find('href="#first-heading"', 1, true) ~= nil, true)
end

T["vendored scripts are served as javascript"] = function()
  child.cmd("OrgPreview")
  local body, code = H.get(URL .. "vendor/morphdom.min.js", { "-D", "-" })
  eq(code, 200)
  eq(body:find("Content-Type: text/javascript\n", 1, true) ~= nil, true)
  eq(body:find("morphdom", 1, true) ~= nil, true)
end

T["vendored stylesheets and their fonts are served"] = function()
  child.cmd("OrgPreview")
  local body, code = H.get(URL .. "vendor/katex.min.css", { "-D", "-" })
  eq(code, 200)
  eq(body:find("Content-Type: text/css\n", 1, true) ~= nil, true)
  -- The stylesheet references its fonts relative to itself.
  eq(body:find("url(fonts/KaTeX_Main-Regular.woff2)", 1, true) ~= nil, true)
  body, code = H.get(URL .. "vendor/fonts/KaTeX_Main-Regular.woff2", { "-D", "-", "-o", "/dev/null" })
  eq(code, 200)
  eq(body:find("Content-Type: font/woff2\n", 1, true) ~= nil, true)
end

T["plugin stylesheets are served from /style/"] = function()
  child.cmd("OrgPreview")
  for _, name in ipairs({ "org.css", "highlight.css" }) do
    local body, code = H.get(URL .. "style/" .. name, { "-D", "-" })
    eq(code, 200)
    eq(body:find("Content-Type: text/css\n", 1, true) ~= nil, true)
  end
end

T["static routes serve nothing outside their directory"] = function()
  child.cmd("OrgPreview")
  -- A servable type that exists one level up: only the ".." segment check
  -- stops it.
  local outside = "assets/probe-outside.js"
  vim.fn.writefile({ "x()" }, outside)
  local codes = {}
  for _, path in ipairs({
    "vendor/../probe-outside.js",
    "vendor/fonts/../../probe-outside.js",
    "style/../probe-outside.js",
  }) do
    local _, code = H.get(URL .. path, { "--path-as-is" })
    codes[#codes + 1] = code
  end
  vim.fn.delete(outside)
  eq(codes, { 404, 404, 404 })
  local _, code
  _, code = H.get(URL .. "vendor/missing.js")
  eq(code, 404)
end

T["buffer edits re-render without saving"] = function()
  child.cmd("OrgPreview")
  vim.wait(500)
  child.lua([[vim.api.nvim_buf_set_lines(0, 0, 0, false, { '* Edited heading' })]])
  child.cmd("doautocmd TextChanged")
  local body
  vim.wait(3000, function()
    body = H.get(URL)
    return body:find("Edited heading", 1, true) ~= nil
  end)
  eq(body:find("<h1[^>]*>Edited heading") ~= nil, true)
end

T["reloading the file from disk re-renders"] = function()
  local path = vim.fn.tempname() .. ".org"
  child.cmd("write " .. path)
  child.cmd("OrgPreview")
  vim.wait(500)
  vim.fn.writefile({ "* Reloaded heading" }, path)
  child.cmd("edit!")
  local body
  vim.wait(3000, function()
    body = H.get(URL)
    return body:find("Reloaded heading", 1, true) ~= nil
  end)
  vim.fn.delete(path)
  eq(body:find("<h1[^>]*>Reloaded heading") ~= nil, true)
end

T["citations resolve against a bibliography next to the file"] = function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile(
    { "@book{knuth84, author = {Donald Knuth}, title = {The TeXbook}, year = {1984}}" },
    dir .. "/refs.bib"
  )
  child.lua([[vim.api.nvim_buf_set_lines(0, 0, -1, false, { '#+bibliography: refs.bib', 'See [cite:@knuth84].' })]])
  child.cmd("write " .. dir .. "/doc.org")
  child.cmd("OrgPreview")
  local body
  vim.wait(3000, function()
    body = H.get(URL)
    return body:find("TeXbook", 1, true) ~= nil
  end)
  vim.fn.delete(dir, "rf")
  eq(body:find("TeXbook", 1, true) ~= nil, true)
end

local function page_mermaid()
  local body = H.get(URL)
  return body:match(' data%-org%-preview%-mermaid="([^"]*)">')
end

local CLASSIC_ATTR = "{&quot;layout&quot;:&quot;dagre&quot;,&quot;look&quot;:&quot;classic&quot;}"
local CLASSIC_ATTR_ALT = "{&quot;look&quot;:&quot;classic&quot;,&quot;layout&quot;:&quot;dagre&quot;}"

local function is_classic(attr)
  return attr == CLASSIC_ATTR or attr == CLASSIC_ATTR_ALT
end

T["mermaid_style defaults to classic"] = function()
  child.cmd("OrgPreview")
  eq(is_classic(page_mermaid()), true)
end

T["mermaid_style option sets the page's mermaid style"] = function()
  child.lua(([[require('org-preview').setup({ open = false, port = %d, mermaid_style = 'modern' })]]):format(PORT))
  child.cmd("OrgPreview")
  eq(page_mermaid(), "{}")
end

T["unknown mermaid_style is reported and falls back to classic"] = function()
  child.lua(([[
    _G.errors = {}
    vim.notify = function(msg, level) if level == vim.log.levels.ERROR then table.insert(errors, msg) end end
    require('org-preview').setup({ open = false, port = %d, mermaid_style = 'fancy' })
  ]]):format(PORT))
  child.cmd("OrgPreview")
  eq(#child.lua_get("errors"), 1)
  eq(child.lua_get("errors[1]"):find("mermaid_style", 1, true) ~= nil, true)
  eq(is_classic(page_mermaid()), true)
end

T[":OrgPreviewMermaidToggle switches the open page and later loads"] = function()
  child.cmd("OrgPreview")
  eq(is_classic(page_mermaid()), true)
  local out = {}
  local proc = vim.system({ "curl", "-s", "-N", "-m", "3", URL .. "events" }, { text = true }, function(r)
    out.stdout = r.stdout
  end)
  vim.wait(300)
  child.cmd("OrgPreviewMermaidToggle")
  vim.wait(4000, function()
    return out.stdout ~= nil
  end)
  proc:wait()
  -- The stream opens with the replayed start-time style; the toggle comes last.
  local events = {}
  for data in out.stdout:gmatch("event: mermaid\ndata: (%b{})\n\n") do
    events[#events + 1] = vim.json.decode(data)
  end
  eq(vim.tbl_isempty(events[#events]), true)
  eq(page_mermaid(), "{}")
  child.cmd("OrgPreviewMermaidToggle")
  eq(is_classic(page_mermaid()), true)
end

T["deleting the buffer stops the preview"] = function()
  child.cmd("OrgPreview")
  vim.wait(500)
  child.cmd("bdelete!")
  local code
  vim.wait(3000, function()
    _, code = H.get(URL)
    return code == 0
  end)
  eq(code, 0)
end

-- Tree for the asset tests:
--   <base>/repo/.git/          makes repo/ the asset root (unless with_git is false)
--   <base>/repo/top.png        reached from the note as ../top.png
--   <base>/repo/notes/note.org
--   <base>/repo/notes/pic.png
--   <base>/repo/notes/leak.png -> <base>/outside/secret.png
-- Binary bytes (high byte, NUL) prove the body is not mangled. No \r:
-- H.get reads curl's output as text, which normalizes line endings.
local PNG = "\137PNG\26\n\0\0\0IHDR"

local function write_bytes(path, data)
  local f = assert(io.open(path, "wb"))
  f:write(data)
  f:close()
end

local function asset_tree(with_git)
  local base = vim.fn.tempname()
  local root = base .. "/repo"
  vim.fn.mkdir(root .. "/notes", "p")
  vim.fn.mkdir(base .. "/outside", "p")
  if with_git then
    vim.fn.mkdir(root .. "/.git", "p")
  end
  write_bytes(root .. "/top.png", PNG .. "top")
  write_bytes(root .. "/notes/pic.png", PNG .. "pic")
  write_bytes(base .. "/outside/secret.png", PNG .. "secret")
  vim.uv.fs_symlink(base .. "/outside/secret.png", root .. "/notes/leak.png")
  local note = root .. "/notes/note.org"
  vim.fn.writefile({ "* Pictures", "[[file:pic.png]]", "", "[[../top.png]]" }, note)
  return base, note
end

local function preview(note)
  child.cmd("edit " .. note)
  child.cmd("OrgPreview")
  local body
  vim.wait(3000, function()
    body = H.get(URL)
    return body:find("<img", 1, true) ~= nil
  end)
  return body
end

local function asset_code(p)
  local _, code = H.get(URL .. "asset?p=" .. p)
  return code
end

T["images next to and above the note are served"] = function()
  local base, note = asset_tree(true)
  local body = preview(note)
  local got = {}
  for src in body:gmatch('<img src="([^"]+)"') do
    local data, code = H.get(URL .. src:gsub("^/", ""))
    got[#got + 1] = { code, data }
  end
  vim.fn.delete(base, "rf")
  eq(got, { { 200, PNG .. "pic" }, { 200, PNG .. "top" } })
end

T["absolute file: images are served, remote images are left alone"] = function()
  local base, note = asset_tree(true)
  vim.fn.writefile({ "[[file:" .. base .. "/repo/top.png]]", "", "[[https://example.com/a.png]]" }, note)
  local body = preview(note)
  local srcs = {}
  for src in body:gmatch('<img src="([^"]+)"') do
    srcs[#srcs + 1] = src
  end
  local data, code = H.get(URL .. srcs[1]:gsub("^/", ""))
  vim.fn.delete(base, "rf")
  eq({ code, data, srcs[2] }, { 200, PNG .. "top", "https://example.com/a.png" })
end

T["assets are sandboxed, so a scripted SVG cannot run in the preview origin"] = function()
  local base, note = asset_tree(true)
  write_bytes(base .. "/repo/notes/evil.svg", '<svg xmlns="http://www.w3.org/2000/svg"><script>x()</script></svg>')
  preview(note)
  local heads = {}
  for _, p in ipairs({ "evil.svg", "pic.png", "note.org", "../../etc/passwd" }) do
    heads[p] = H.get(URL .. "asset?p=" .. p, { "-D", "-", "-o", "/dev/null" })
  end
  vim.fn.delete(base, "rf")
  for p, head in pairs(heads) do
    eq({ p, head:find("Content-Security-Policy: sandbox\n", 1, true) ~= nil }, { p, true })
    eq({ p, head:find("X-Content-Type-Options: nosniff\n", 1, true) ~= nil }, { p, true })
  end
end

T["asset paths leaving the project root are refused"] = function()
  local base, note = asset_tree(true)
  preview(note)
  local codes = {
    asset_code("../../etc/passwd"),
    asset_code("../../../../../../../../etc/passwd"),
    asset_code("%2Fetc%2Fpasswd"),
    asset_code("../../outside/secret.png"),
    asset_code("leak.png"),
  }
  vim.fn.delete(base, "rf")
  eq(codes, { 403, 403, 403, 403, 403 })
end

T["asset serves image types only"] = function()
  local base, note = asset_tree(true)
  preview(note)
  local code = asset_code("note.org")
  vim.fn.delete(base, "rf")
  eq(code, 403)
end

T["without a git repo the note's directory is the asset root"] = function()
  local base, note = asset_tree(false)
  preview(note)
  local codes = { asset_code("pic.png"), asset_code("../top.png") }
  vim.fn.delete(base, "rf")
  eq(codes, { 200, 403 })
end

return T
