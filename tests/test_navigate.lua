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
  local place = vim.json.decode(data).place
  eq({ place.index, place.heading }, { 2, true })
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

-- The names and data of the messages the page gets while fn runs.
local function messages(fn)
  local out
  local proc = vim.system({ "curl", "-s", "-N", "-m", "3", URL .. "/events" }, { text = true }, function(r)
    out = r.stdout
  end)
  vim.wait(300)
  fn()
  proc:wait()
  vim.wait(1000, function()
    return out ~= nil
  end)
  local list = {}
  for block in vim.gsplit(out, "\n\n", { plain = true, trimempty = true }) do
    local data = block:match("data: ([^\n]*)")
    if data then
      list[#list + 1] = { name = block:match("event: (%w+)") or "content", data = vim.json.decode(data) }
    end
  end
  return list
end

T["Back shows the view the page had, once its document is there"] = function()
  open("file:sub/b.org::*Second")
  page_shows("First")
  local got = messages(function()
    H.post(URL .. "/jump", '{"delta":-1,"view":{"index":1,"offset":-20}}')
  end)
  local content, reveal
  for i, m in ipairs(got) do
    if m.name == "content" and m.data:find("Intro", 1, true) then
      content = content or i
    elseif m.name == "reveal" then
      reveal = i
      eq(m.data, { view = { index = 1, offset = -20 } })
    elseif m.name == "sync" and content then
      -- The marker follows, the page stays where the reader left it.
      eq(m.data.scroll, false)
    end
  end
  eq(content ~= nil and reveal ~= nil and content < reveal, true)
end

T["Back within a file shows the view the page had"] = function()
  open("*Target")
  vim.wait(500)
  local got = messages(function()
    H.post(URL .. "/jump", '{"delta":-1,"view":{"index":0,"offset":0}}')
  end)
  eq(where(), { "a.org", 1 })
  local reveals = vim.tbl_filter(function(m)
    return m.name == "reveal"
  end, got)
  eq(#reveals, 1)
  eq(got[#got].name, "sync")
  eq(got[#got].data.scroll, false)
end

T["Back leads to where each entry was left, also when lines repeat"] = function()
  vim.fn.writefile({ "intro", "* One", "", "* Two", "", "text" }, dir .. "/rep.org")
  child.cmd("edit " .. dir .. "/rep.org")
  page_shows("text")
  local function go(route, msg)
    eq(select(2, H.post(URL .. route, vim.json.encode(msg))), 204)
    return where()[2]
  end
  for i, index in ipairs({ 1, 2, 1, 2 }) do
    go("/heading", { index = index, from = "t/" .. i - 1 })
  end
  -- An edit moves the lines, and the places with them.
  child.api.nvim_buf_set_lines(0, 0, 0, false, { "new" })
  local lines = {}
  for pos = 3, 0, -1 do
    lines[#lines + 1] = go("/jump", { delta = -1, from = "t/" .. pos + 1, to = "t/" .. pos })
  end
  eq(lines, { 3, 5, 3, 2 })
  eq(go("/jump", { delta = 4, from = "t/0", to = "t/4" }), 5)
end

T["scrolling or selecting in the old document leaves the new one alone"] = function()
  child.lua("require('org-preview').opts.backend = { cmd = { 'sh', '-c', 'sleep 5' } }")
  vim.fn.writefile(vim.fn["repeat"]({ "text" }, 200), dir .. "/long.org")
  child.cmd("edit " .. dir .. "/long.org")
  H.post(URL .. "/scroll", '{"index":0,"fraction":0.9,"ratio":0.5}')
  H.post(URL .. "/select", '{"index":0,"fraction":0.9,"text":"text"}')
  eq({ where(), child.fn.line("w0") }, { { "long.org", 1 }, 1 })
end

T["a click in the contents is a jump to that heading"] = function()
  vim.fn.writefile({ "intro", "* Same", "* COMMENT Hidden", "* Same", "text" }, dir .. "/toc.org")
  child.cmd("edit " .. dir .. "/toc.org")
  page_shows("text")
  child.cmd("normal! G")
  -- The page counts the headings it shows.
  local got = messages(function()
    eq(select(2, H.post(URL .. "/heading", '{"index":2}')), 204)
  end)
  eq(where(), { "toc.org", 4 })
  local places = {}
  for i, m in ipairs(got) do
    if m.name == "reveal" then
      places[#places + 1] = m.data.place.index
      eq(got[i + 1].data.scroll, false)
    end
  end
  eq(places, { 2 })
  child.cmd('exe "normal! \\<C-o>"')
  eq(where(), { "toc.org", 5 })
  for body, code in pairs({ ['{"index":3}'] = 404, ['{"index":0}'] = 400, ['{"index":"1"}'] = 400, ["{}"] = 400 }) do
    eq({ body, select(2, H.post(URL .. "/heading", body)) }, { body, code })
  end
  eq(where(), { "toc.org", 5 })
end

T["the page leads after a followed link, until Neovim moves"] = function()
  local lines = { "* Top" }
  for i = 1, 80 do
    lines[#lines + 1] = "text " .. i
  end
  vim.list_extend(lines, { "* End", "last words" })
  vim.fn.writefile(lines, dir .. "/long.org")
  -- The scroll positions the page gets from Neovim for the last heading.
  local function scrolls(got)
    return vim.tbl_filter(function(m)
      return m.name == "sync" and m.data.index == 2 and m.data.scroll ~= false
    end, got)
  end
  -- From another file, then within the file.
  for _, target in ipairs({ "file:long.org::*End", "*End" }) do
    local got = messages(function()
      open(target)
      vim.wait(1500)
      -- A new render alone does not take the lead back.
      child.cmd("doautocmd TextChanged")
    end)
    eq(where(), { "long.org", 82 })
    eq(scrolls(got), {})
    got = messages(function()
      child.cmd("normal! j")
      child.cmd("doautocmd CursorMoved")
    end)
    eq(#scrolls(got) > 0, true)
    child.cmd("normal! gg")
    child.cmd("doautocmd CursorMoved")
    vim.wait(300)
  end
end

T["the page gets no position before the document it belongs to"] = function()
  local got = messages(function()
    child.cmd("edit " .. dir .. "/sub/b.org")
    child.cmd("normal! G")
    child.cmd("doautocmd CursorMoved")
  end)
  local content
  local early = 0
  for i, m in ipairs(got) do
    if m.name == "content" and m.data:find("First", 1, true) then
      content = content or i
    elseif m.name == "sync" and not content then
      early = early + 1
    end
  end
  eq(content ~= nil, true)
  -- One is the replay a page gets when it connects.
  eq(early, 1)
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
