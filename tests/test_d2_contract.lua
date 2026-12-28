-- Contract tests against the real d2 (the version mise.toml pins): what
-- d2.lua relies on in d2's output. Skipped locally without d2; in CI a
-- missing d2 fails.
local H = require("tests.helpers")
local eq = MiniTest.expect.equality
local child = H.new_child()
local PORT = H.free_port()
local URL = "http://127.0.0.1:" .. PORT .. "/"
local DIR

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      if vim.fn.executable("pandoc") == 0 then
        MiniTest.skip("pandoc not installed")
      end
      if vim.fn.executable("d2") == 0 and not vim.env.CI then
        MiniTest.skip("d2 not installed")
      end
      H.restart(child)
      child.cmd("runtime plugin/org-preview.lua")
      DIR = vim.fn.tempname()
      vim.fn.mkdir(DIR, "p")
      child.lua("require('org-preview').setup({ open = false, port = ... })", { PORT })
    end,
    post_case = function()
      child.lua("require('org-preview').stop()")
      vim.fn.delete(DIR, "rf")
    end,
    post_once = child.stop,
  },
})

--- Preview a note with one d2 block of these lines; returns its hash.
local function diagram(lines)
  local doc = { "#+begin_src d2" }
  vim.list_extend(doc, lines)
  doc[#doc + 1] = "#+end_src"
  vim.fn.writefile(doc, DIR .. "/note.org")
  child.cmd("edit " .. DIR .. "/note.org")
  child.cmd("OrgPreview")
  local hash
  vim.wait(5000, function()
    hash = H.get(URL):match('data%-d2="(%x+)"')
    return hash ~= nil
  end)
  return hash
end

local function boards(hash, scheme)
  local body, code
  vim.wait(20000, function()
    body, code = H.get(URL .. ("d2/%s/%s/boards.json"):format(hash, scheme or "light"))
    return code ~= 202
  end, 100)
  return body, code
end

local function svg(hash, board, scheme)
  return (H.get(URL .. ("d2/%s/%s/%s.svg"):format(hash, scheme or "light", board)))
end

T["all boards, imported ones too, with kind and steps in source order"] = function()
  vim.fn.writefile({ "q -> r" }, DIR .. "/part.d2")
  local hash = diagram({
    "x: {link: layers.detail}",
    "layers: {",
    "  detail: {",
    "    y",
    "    back: {link: _}",
    "    steps: {",
    "      zb: { y.style.fill: red }",
    "      za: { z }",
    "    }",
    "  }",
    "  imp: @part",
    "}",
  })
  local body, code = boards(hash)
  eq(code, 200)
  eq(vim.json.decode(body, { luanil = { object = true } }), {
    { id = "/", path = "index" },
    { id = "detail", path = "detail/index", parent = "/", kind = "layer", name = "detail" },
    { id = "detail/zb", path = "detail/zb", parent = "detail", kind = "step", name = "zb" },
    { id = "detail/za", path = "detail/za", parent = "detail", kind = "step", name = "za" },
    { id = "imp", path = "imp", parent = "/", kind = "layer", name = "imp" },
  })
  -- Board links are relative hrefs to the board's file.
  eq(svg(hash, "index"):find('href="detail/index.svg"', 1, true) ~= nil, true)
  eq(svg(hash, "detail/index"):find('href="../index.svg"', 1, true) ~= nil, true)
  eq(svg(hash, "imp"):find("q", 1, true) ~= nil, true)
end

T["a board keeps its id when a sibling of another kind moves its file"] = function()
  local function ids(lines)
    local list = vim.json.decode((boards(diagram(lines))))
    local by_id = {}
    for _, b in ipairs(list) do
      by_id[b.id] = b.path
    end
    return by_id
  end
  eq(ids({ "x", "layers: { detail: { y } }" }), { ["/"] = "index", detail = "detail" })
  eq(
    ids({ "x", "layers: { detail: { y } }", "scenarios: { alt: { z } }" }),
    { ["/"] = "index", detail = "layers/detail", alt = "scenarios/alt" }
  )
end

T["a dark-theme-id leaves no OS-dependent colours"] = function()
  local hash = diagram({ "vars: { d2-config: { dark-theme-id: 200 } }", "a -> b" })
  for _, scheme in ipairs({ "light", "dark" }) do
    local _, code = boards(hash, scheme)
    eq(code, 200)
    local text = svg(hash, "index", scheme)
    local media = text:match("@media screen and %(prefers%-color%-scheme:dark%)%s*(%b{})")
    eq(media ~= nil, true)
    local base = text:gsub("@media screen and %(prefers%-color%-scheme:dark%)%s*%b{}", "")
    local differing = {}
    for rule in media:sub(2, -2):gmatch("[^{}]+%b{}") do
      if not base:find(vim.trim(rule), 1, true) then
        differing[#differing + 1] = rule
      end
    end
    eq(differing, {})
  end
end

T["local images are embedded, icon URLs stay URLs without a network fetch"] = function()
  -- A 1x1 PNG.
  local png = vim.base64.decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
  )
  local f = assert(io.open(DIR .. "/dot.png", "wb"))
  f:write(png)
  f:close()
  local hash = diagram({ "a: { icon: ./dot.png }", "b: { icon: https://example.invalid/i.svg }" })
  local _, code = boards(hash)
  eq(code, 200)
  local text = svg(hash, "index")
  eq(text:find("data:image/png;base64,", 1, true) ~= nil, true)
  eq(text:find('href="https://example.invalid/i.svg"', 1, true) ~= nil, true)
end

T["a broken diagram answers 422 with d2's message"] = function()
  local hash = diagram({ "a -> {" })
  local body, code = boards(hash)
  eq(code, 422)
  eq(body:find("maps must be terminated with }", 1, true) ~= nil, true)
end

return T
