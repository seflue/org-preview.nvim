-- Following org links clicked in the preview, and the preview following
-- the active buffer. The page's POSTs are sent with curl.
local H = require("tests.helpers")
local eq = MiniTest.expect.equality
local child = H.new_child()
local PORT = H.free_port()
local URL = "http://127.0.0.1:" .. PORT

local dir

local function project()
  dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/.git", "p")
  vim.fn.mkdir(dir .. "/sub", "p")
  vim.fn.writefile({
    "#+TITLE: A",
    "* Intro",
    "[[file:sub/b.org::*Second]]",
    "* Target",
    ":PROPERTIES:",
    ":CUSTOM_ID: tcid",
    ":END:",
  }, dir .. "/a.org")
  vim.fn.writefile({ "* First", "text", "* Second", "with <<anchor>> here" }, dir .. "/sub/b.org")
  vim.fn.writefile({ "# Notes", "", "Markdown *body*." }, dir .. "/n.md")
  vim.fn.writefile({ "plain" }, dir .. "/plain.txt")
  dir = vim.uv.fs_realpath(dir)
end

local function open(target)
  return H.post(URL .. "/open", vim.json.encode({ target = target }))
end

local function where()
  return child.lua_get("{ vim.fs.basename(vim.api.nvim_buf_get_name(0)), vim.fn.line('.') }")
end

-- Waits until the page served at / contains `text`.
local function page_shows(text)
  local body
  vim.wait(3000, function()
    body = H.get(URL .. "/")
    return body:find(text, 1, true) ~= nil
  end)
  return body:find(text, 1, true) ~= nil
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      if vim.fn.executable("pandoc") == 0 then
        MiniTest.skip("pandoc not installed")
      end
      project()
      H.restart(child)
      child.cmd("runtime plugin/org-preview.lua")
      child.lua(([[
        _G.notes = {}
        vim.notify = function(msg, level) table.insert(_G.notes, msg) end
        require('org-preview').setup({ open = false, port = %d, debounce_ms = 50 })
      ]]):format(PORT))
      child.cmd("edit " .. dir .. "/a.org")
      child.cmd("OrgPreview")
      page_shows("Intro")
    end,
    post_case = function()
      child.lua("require('org-preview').stop()")
      vim.fn.delete(dir, "rf")
    end,
    post_once = child.stop,
  },
})

T["a file link with a heading search opens the heading and the preview follows"] = function()
  local _, code = open("file:sub/b.org::*Second")
  eq(code, 204)
  eq(where(), { "b.org", 3 })
  eq(page_shows("First"), true)
end

T["heading, custom-id and text searches jump inside the files"] = function()
  eq(select(2, open("*Target")), 204)
  eq(where(), { "a.org", 4 })
  child.cmd("normal! gg")
  eq(select(2, open("#tcid")), 204)
  eq(where(), { "a.org", 4 })
  eq(select(2, open("file:sub/b.org::anchor")), 204)
  eq(where(), { "b.org", 4 })
end

T["with the file in two windows, a link opens in the current one"] = function()
  -- vsplit makes the left window current; move to the right, the second in order.
  child.cmd("vsplit | wincmd l")
  local current = child.api.nvim_get_current_win()
  eq(select(2, open("*Target")), 204)
  eq(child.api.nvim_get_current_win(), current)
  eq(where(), { "a.org", 4 })
  eq(child.lua_get("vim.fn.line('.', vim.fn.win_getid(1))"), 1)
end

T["a markdown target is rendered as markdown"] = function()
  eq(select(2, open("file:n.md")), 204)
  eq(where(), { "n.md", 1 })
  eq(page_shows("<em>body</em>"), true)
end

T["refused and unresolved links leave Neovim where it was"] = function()
  local cases = {
    { "shell:touch " .. dir .. "/pwned", 403 },
    { "elisp:(kill-emacs)", 403 },
    { "file:../outside.org", 404 },
    { "file:missing.org", 404 },
    { "*No such heading", 404 },
    { "id:abc", 404 },
  }
  vim.fn.writefile({ "* O" }, vim.fs.dirname(dir) .. "/outside.org")
  for _, case in ipairs(cases) do
    local _, code = open(case[1])
    eq({ case[1], code }, case)
    eq(where(), { "a.org", 1 })
  end
  vim.fn.delete(vim.fs.dirname(dir) .. "/outside.org")
  eq(vim.fn.filereadable(dir .. "/pwned"), 0)
  -- Each refusal says why in Neovim.
  local notes = child.lua_get("_G.notes")
  eq(#notes, #cases)
  eq(notes[1]:find("not allowed", 1, true) ~= nil, true)
  eq(notes[6]:find("nvim-orgmode", 1, true) ~= nil, true)
end

T["a refusal fits the command line, so no Press ENTER prompt holds clicks back"] = function()
  child.o.columns = 30
  local _, code = open("file:a-missing-file-whose-name-is-much-longer-than-the-command-line.org")
  eq(code, 404)
  local note = child.lua_get("_G.notes[1]")
  eq(vim.fn.strdisplaywidth(note) <= child.lua_get("vim.v.echospace"), true)
  eq(note:find("\n", 1, true), nil)
end

T["an id link opens what nvim-orgmode finds for it"] = function()
  child.lua(([[
    package.loaded.orgmode = { files = {
      find_files_with_property = function() return {} end,
      find_headlines_with_property = function(_, _, id)
        if id ~= 'b-second' then return {} end
        return { { file = { filename = %q }, get_range = function() return { start_line = 3 } end } }
      end,
    } }
  ]]):format(dir .. "/sub/b.org"))
  eq(select(2, open("id:b-second")), 204)
  eq(where(), { "b.org", 3 })
end

T["the preview is asked to show the heading a link led to"] = function()
  local out = {}
  local proc = vim.system({ "curl", "-s", "-N", "-m", "3", URL .. "/events" }, { text = true }, function(r)
    out.stdout = r.stdout
  end)
  vim.wait(300)
  open("file:sub/b.org::*Second")
  proc:wait()
  local stream = out.stdout or ""
  local reveal, _, data = stream:find("event: reveal\ndata: ([^\n]*)")
  eq(vim.json.decode(data), { heading = "Second", nth = 1 })
  -- After the new content, or the page would look for it in the old one.
  local content = select(2, stream:find('data: "[^\n]*First', 1))
  eq(content ~= nil and content < reveal, true)
end

T["the tab's title and icon follow the previewed buffer"] = function()
  local project = vim.fs.basename(dir)
  local _, _, icon = H.get(URL .. "/"):find('<link rel="icon" type="image/svg%+xml" href="(/icon/%x+%.svg)">')
  eq(H.get(URL .. icon):find("<svg", 1, true) ~= nil, true)
  local head = H.get(URL .. icon, { "-D", "-", "-o", "/dev/null" }):gsub("\r", "")
  eq(head:find("Content-Security-Policy: sandbox\n", 1, true) ~= nil, true)
  eq(head:find("Content-Type: image/svg+xml\n", 1, true) ~= nil, true)
  eq(select(2, H.get(URL .. "/icon/0123456789abcdef.svg")), 404)

  -- An own icon is there after a reload.
  vim.fn.writefile({ "<svg/>" }, dir .. "/.org-preview.svg")
  icon = H.get(URL .. "/"):match('href="(/icon/%x+%.svg)"')
  eq(H.get(URL .. icon), "<svg/>\n")

  local out
  local proc = vim.system({ "curl", "-s", "-N", "-m", "3", URL .. "/events" }, { text = true }, function(r)
    out = r.stdout
  end)
  vim.wait(300)
  open("file:n.md")
  proc:wait()
  vim.wait(1000, function()
    return out ~= nil
  end)
  local titles = {}
  for data in out:gmatch("event: tab\ndata: ([^\n]*)") do
    local msg = vim.json.decode(data)
    eq(msg.icon, icon)
    titles[#titles + 1] = msg.title
  end
  eq({ titles[1], titles[#titles] }, { "a.org · " .. project, "n.md · " .. project })
  eq(H.get(URL .. "/"):match("<title>(.-)</title>"), "n.md · " .. project)
end

T["jump messages walk the jumplist like C-o and C-i"] = function()
  child.cmd("normal! G")
  open("file:sub/b.org::*Second")
  open("*First")
  eq(where(), { "b.org", 1 })
  eq(select(2, H.post(URL .. "/jump", '{"delta":-1}')), 204)
  eq(where(), { "b.org", 3 })
  eq(select(2, H.post(URL .. "/jump", '{"delta":-1}')), 204)
  eq(where(), { "a.org", 7 })
  eq(page_shows("Intro"), true)
  eq(select(2, H.post(URL .. "/jump", '{"delta":2}')), 204)
  eq(where(), { "b.org", 1 })
  for _, bad in ipairs({ '{"delta":0}', '{"delta":"-1"}', '{"delta":1.5}', '{"delta":-1000}', "{}" }) do
    eq({ bad, select(2, H.post(URL .. "/jump", bad)) }, { bad, 400 })
  end
end

T["the preview follows the active org or markdown buffer"] = function()
  child.cmd("edit " .. dir .. "/sub/b.org")
  eq(page_shows("First"), true)
  child.cmd("edit " .. dir .. "/n.md")
  eq(page_shows("<em>body</em>"), true)
  -- Other buffers leave the preview alone.
  child.cmd("edit " .. dir .. "/plain.txt")
  child.cmd("help")
  vim.wait(300)
  eq(page_shows("<em>body</em>"), true)
end

T[":OrgPreviewFollowToggle stops and resumes following"] = function()
  child.cmd("OrgPreviewFollowToggle")
  child.cmd("edit " .. dir .. "/sub/b.org")
  vim.wait(300)
  eq(page_shows("Intro"), true)
  eq(H.get(URL .. "/"):find("First", 1, true), nil)
  -- Turning it back on shows the buffer Neovim is in.
  child.cmd("OrgPreviewFollowToggle")
  eq(page_shows("First"), true)
end

T["the follow option sets the default"] = function()
  child.lua("require('org-preview').stop()")
  child.lua(
    ([[require('org-preview').setup({ open = false, port = %d, debounce_ms = 50, follow = false })]]):format(PORT)
  )
  child.cmd("OrgPreview")
  child.cmd("edit " .. dir .. "/sub/b.org")
  vim.wait(300)
  eq(page_shows("Intro"), true)
  eq(H.get(URL .. "/"):find("First", 1, true), nil)
end

T["on_navigate may take a buffer over"] = function()
  child.lua("require('org-preview').stop()")
  child.lua(([[
    _G.seen = {}
    require('org-preview').setup({ open = false, port = %d, debounce_ms = 50,
      on_navigate = function(buf, ft)
        table.insert(_G.seen, { vim.fs.basename(vim.api.nvim_buf_get_name(buf)), ft })
        return ft == 'markdown'
      end })
  ]]):format(PORT))
  child.cmd("OrgPreview")
  child.cmd("edit " .. dir .. "/n.md")
  vim.wait(300)
  eq(page_shows("Intro"), true)
  child.cmd("edit " .. dir .. "/sub/b.org")
  eq(page_shows("First"), true)
  eq(child.lua_get("_G.seen"), { { "n.md", "markdown" }, { "b.org", "org" } })
end

return T
