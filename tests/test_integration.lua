local H = require("tests.helpers")
local eq = MiniTest.expect.equality
local child = H.new_child()
local PORT = H.free_port()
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

T["the page only runs its own scripts"] = function()
  child.cmd("OrgPreview")
  local head, body
  vim.wait(3000, function()
    head = H.get(URL, { "-D", "-", "-o", "/dev/null" })
    body = H.get(URL)
    return body:find("First heading", 1, true) ~= nil
  end)
  local csp = head:match("Content%-Security%-Policy: ([^\r\n]*)")
  local inline = body:match("<script>(.-)</script>")
  local digest = vim.system({ "sh", "-c", "openssl dgst -sha256 -binary | base64" }, { stdin = inline }):wait().stdout
  eq(csp, ("script-src 'self' 'sha256-%s'; object-src 'none'; base-uri 'none'"):format(vim.trim(digest)))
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
  eq(body:find("/style/org.css", 1, true) ~= nil, true)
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

--- Replace the buffer, re-render, and wait until the page holds want.
local function render_lines(lines, want)
  child.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, ...)", { lines })
  child.cmd("doautocmd TextChanged")
  local body
  vim.wait(5000, function()
    body = H.get(URL)
    return body:find(want, 1, true) ~= nil
  end)
  return body
end

T["a line pandoc cannot read shows as text under a banner"] = function()
  child.cmd("OrgPreview")
  vim.wait(500)
  local body = render_lines({ "* Kept heading", "- a \\{x\\} b", "- fine" }, "org-preview-banner")
  eq(body:find('<a href="#org-preview-unparsed-2">Line 2</a>', 1, true) ~= nil, true)
  eq(body:find('id="org-preview-unparsed-2"', 1, true) ~= nil, true)
  eq(body:find("Kept heading", 1, true) ~= nil, true)
  body = render_lines({ "* Kept heading", "- a {x} b", "- fine" }, "a {x} b")
  eq(body:find("org-preview-banner", 1, true), nil)
  eq(body:find("org-preview-unparsed", 1, true), nil)
end

T["a render that fails shows the error over the last good content"] = function()
  child.lua([[
    require('org-preview').setup({
      open = false, port = ]] .. PORT .. [[, debounce_ms = 50,
      backend = { cmd = { 'sh', '-c', 'in=$(cat); case $in in *BAD*) echo broken >&2; exit 3;; esac; printf %s "$in"' } },
    })
  ]])
  child.cmd("OrgPreview")
  vim.wait(500)
  render_lines({ "good text" }, "good text")
  local body = render_lines({ "good text", "BAD" }, "org-preview-banner")
  eq(body:find("<li>Line 2: broken</li>", 1, true) ~= nil, true)
  eq(body:find("good text", 1, true) ~= nil, true)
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

local function page_theme()
  return H.get(URL):match(' data%-org%-preview%-theme="([^"]*)"')
end

T["theme defaults to VitePress"] = function()
  child.cmd("OrgPreview")
  eq(page_theme(), "VitePress")
end

T["theme option sets the page's default theme"] = function()
  child.lua(([[require('org-preview').setup({ open = false, port = %d, theme = 'Modus sans' })]]):format(PORT))
  child.cmd("OrgPreview")
  eq(page_theme(), "Modus sans")
end

T["unknown theme is reported and falls back to VitePress"] = function()
  child.lua(([[
    _G.errors = {}
    vim.notify = function(msg, level) if level == vim.log.levels.ERROR then table.insert(errors, msg) end end
    require('org-preview').setup({ open = false, port = %d, theme = 'Selenized' })
  ]]):format(PORT))
  child.cmd("OrgPreview")
  eq(#child.lua_get("errors"), 1)
  eq(child.lua_get("errors[1]"):find("theme", 1, true) ~= nil, true)
  eq(page_theme(), "VitePress")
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

-- Starts the preview and waits for its first render. The render pushes the
-- position once more, forced; a test that counts sync events must start
-- after it, or a slow pandoc run lands that push among its own.
local function start_preview()
  child.cmd("OrgPreview")
  vim.wait(5000, function()
    return H.get(URL):find('<main id="org%-preview%-root">%s*<[^/]') ~= nil
  end)
end

-- Collects the `sync` events of the page's event stream as they arrive.
local function sync_stream()
  local chunks = {}
  local proc = vim.system({ "curl", "-s", "-N", "-m", "5", URL .. "events" }, {
    text = true,
    stdout = function(_, data)
      chunks[#chunks + 1] = data
    end,
  })
  vim.wait(300)
  return function()
    local events = {}
    for data in table.concat(chunks):gmatch("event: sync\ndata: (%b{})\n\n") do
      events[#events + 1] = vim.json.decode(data)
    end
    return events
  end,
    proc
end

local function set_cursor(line)
  child.api.nvim_win_set_cursor(0, { line, 0 })
  child.cmd("doautocmd CursorMoved")
end

local function set_sync_doc()
  child.lua([[vim.api.nvim_buf_set_lines(0, 0, -1, false, {
    '* One', 'a', 'b', 'c', '* Two', 'd', 'e', 'f',
  })]])
end

T["moving the cursor pushes its anchor and screen height"] = function()
  set_sync_doc()
  start_preview()
  local events, proc = sync_stream()
  set_cursor(7)
  vim.wait(2000, function()
    local last = events()[#events()]
    return last ~= nil and last.index == 2
  end)
  proc:kill()
  local last = events()[#events()]
  -- Line 7 is the third of four lines under the second heading; its middle is 2.5 lines in.
  eq({ last.on, last.index, last.fraction }, { true, 2, 2.5 / 4 })
  local expected = (child.fn.winline() - 0.5) / child.api.nvim_win_get_height(0)
  eq(math.abs(last.ratio - expected) < 1e-9, true)
end

T["moving the cursor pushes the words of its line, or the heading"] = function()
  child.lua([[vim.api.nvim_buf_set_lines(0, 0, -1, false, {
    '* One', ':PROPERTIES:', ':ID: x', ':END:', 'Some *bold* words', '* Two',
  })]])
  start_preview()
  local events, proc = sync_stream()
  local function sync_fraction(line)
    return require("org-preview.sync").line_to_anchor({ 1, 6 }, line, 6).fraction
  end
  local function at(line)
    set_cursor(line)
    vim.wait(2000, function()
      local last = events()[#events()]
      return last ~= nil and last.fraction == sync_fraction(line)
    end)
    local last = events()[#events()]
    return { last.heading, last.words, last.near }
  end
  eq(at(5), { nil, { "Some", "bold", "words" }, 0 })
  eq(at(3), { nil, { "Some", "bold", "words" }, 1 })
  eq(at(1), { true, nil, nil })
  proc:kill()
end

T["a cursor that stays put pushes nothing more"] = function()
  set_sync_doc()
  start_preview()
  local events, proc = sync_stream()
  set_cursor(7)
  vim.wait(300)
  local n = #events()
  set_cursor(7)
  vim.wait(300)
  proc:kill()
  eq(#events(), n)
end

T["a page that connects later gets the position"] = function()
  set_sync_doc()
  start_preview()
  vim.wait(300)
  local events, proc = sync_stream()
  proc:kill()
  local last = events()[#events()]
  eq({ last.on, last.index, last.fraction }, { true, 1, 0.5 / 4 })
end

T["a render pushes the position again"] = function()
  set_sync_doc()
  start_preview()
  local events, proc = sync_stream()
  local n = #events()
  child.lua([[vim.api.nvim_buf_set_lines(0, 0, 0, false, { '* Edited' })]])
  child.cmd("doautocmd TextChanged")
  vim.wait(3000, function()
    return #events() > n
  end)
  proc:kill()
  eq(#events() > n, true)
end

T["toggle_sync switches the page's marker and the cursor pushes"] = function()
  set_sync_doc()
  start_preview()
  local events, proc = sync_stream()
  child.lua("require('org-preview').toggle_sync()")
  vim.wait(300)
  eq(events()[#events()].on, false)
  local n = #events()
  set_cursor(7)
  vim.wait(300)
  eq(#events(), n)
  child.lua("require('org-preview').toggle_sync()")
  vim.wait(300)
  proc:kill()
  local last = events()[#events()]
  eq({ last.on, last.index }, { true, 2 })
end

T["sync = false starts with the page's sync off"] = function()
  child.lua(([[require('org-preview').setup({ open = false, port = %d, sync = false })]]):format(PORT))
  start_preview()
  vim.wait(300)
  local events, proc = sync_stream()
  proc:kill()
  eq(events()[#events()].on, false)
end

-- Two sections of 40 lines each: section 1 is lines 1-41, section 2 lines 42-82.
local function set_long_doc()
  child.lua([[
    local lines = { '* One' }
    for i = 1, 40 do lines[#lines + 1] = 'one ' .. i end
    lines[#lines + 1] = '* Two'
    for i = 1, 40 do lines[#lines + 1] = 'two ' .. i end
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  ]])
end

local function scroll(index, fraction, ratio)
  return select(2, H.post(URL .. "scroll", vim.json.encode({ index = index, fraction = fraction, ratio = ratio })))
end

local function view()
  return child.lua_get("{ vim.fn.line('w0'), vim.fn.line('.') }")
end

T["scrolling the window without moving the cursor pushes its new screen height"] = function()
  set_long_doc()
  start_preview()
  local events, proc = sync_stream()
  set_cursor(30)
  vim.wait(300)
  local height = child.api.nvim_win_get_height(0)
  for _, case in ipairs({ { "zt", 0.5 / height }, { "zb", (height - 0.5) / height } }) do
    child.cmd("normal! " .. case[1])
    child.cmd("doautocmd WinScrolled")
    vim.wait(2000, function()
      local last = events()[#events()]
      return last ~= nil and math.abs(last.ratio - case[2]) < 1e-9
    end)
    local last = events()[#events()]
    eq({ case[1], math.abs(last.ratio - case[2]) < 1e-9 }, { case[1], true })
  end
  proc:kill()
end

T["a window scrolled from another one, as by a picker, pushes its position"] = function()
  set_long_doc()
  start_preview()
  local win = child.api.nvim_get_current_win()
  local events, proc = sync_stream()
  child.cmd("split | enew")
  vim.wait(300)
  child.lua(
    ("vim.api.nvim_win_call(%d, function() vim.api.nvim_win_set_cursor(0, { 62, 0 }); vim.cmd('normal! zt') end)"):format(
      win
    )
  )
  child.cmd("redraw")
  vim.wait(2000, function()
    local last = events()[#events()]
    return last ~= nil and last.index == 2
  end)
  proc:kill()
  local last = events()[#events()]
  eq({ last.index, last.fraction, last.ratio }, { 2, 20.5 / 41, 0.5 / child.api.nvim_win_get_height(win) })
end

T["POST /scroll puts the anchor at the same relative height and keeps the cursor"] = function()
  set_long_doc()
  child.cmd("OrgPreview")
  child.api.nvim_win_set_cursor(0, { 62, 0 })
  eq(scroll(2, 0.5, 0.25), 204)
  -- Anchor (2, 0.5) is line 62 of section 42-82.
  local row = math.floor(0.25 * child.api.nvim_win_get_height(0))
  eq(view(), { 62 - row, 62 })
  eq(scroll(2, 0.5, 0.5), 204)
  row = math.floor(0.5 * child.api.nvim_win_get_height(0))
  eq(view(), { 62 - row, 62 })
end

T["POST /scroll finds the line by the words the page shows there"] = function()
  set_long_doc()
  child.cmd("OrgPreview")
  local function post(msg)
    return select(2, H.post(URL .. "scroll", vim.json.encode(msg)))
  end
  -- Words: their line goes to the top row, whatever the fraction says.
  eq(post({ index = 1, fraction = 0.9, ratio = 0, text = "one 7" }), 204)
  eq(view()[1], 8)
  -- The reading height on a heading: the heading's line.
  eq(post({ index = 2, fraction = 0.5, ratio = 0, text = "two 1", heading = true }), 204)
  eq(view()[1], 42)
  -- Halfway through the blank gap above "one 20" (line 21): halfway from "one 11" (line 12).
  child.lua("vim.api.nvim_buf_set_lines(0, 12, 20, false, { '', '', '', '', '', '', '', '' })")
  eq(post({ index = 1, fraction = 0.1, ratio = 0, text = "one 20", gap = 0.5 }), 204)
  eq(view()[1], 17)
end

T["POST /scroll puts the line nearest its row when a wrapped line is above it"] = function()
  set_long_doc()
  child.cmd("OrgPreview")
  child.o.columns = 40
  -- Line 50 wraps to 5 rows. Line 53 ("two 11"), asked for row 5, is 2 rows
  -- off with line 50 on top (row 7) and 3 rows off with line 51 (row 2).
  child.api.nvim_buf_set_lines(0, 49, 50, false, { string.rep("word ", 39) })
  local height = child.api.nvim_win_get_height(0)
  eq(
    select(
      2,
      H.post(URL .. "scroll", vim.json.encode({ index = 2, fraction = 0, ratio = 5.5 / height, text = "two 11" }))
    ),
    204
  )
  eq(view()[1], 50)
end

T["POST /scroll moves the cursor only as far as it has to"] = function()
  set_long_doc()
  child.cmd("OrgPreview")
  child.cmd("set scrolloff=3")
  eq(scroll(2, 0.5, 0.5), 204)
  local top, cursor = unpack(view())
  eq(top, 62 - math.floor(0.5 * child.api.nvim_win_get_height(0)))
  eq(cursor, top + 3)
end

T["POST /scroll scrolls the window that shows the buffer when another is current"] = function()
  set_long_doc()
  child.cmd("OrgPreview")
  local win = child.api.nvim_get_current_win()
  child.api.nvim_win_set_cursor(win, { 62, 0 })
  child.cmd("vsplit | enew")
  eq(scroll(2, 0.5, 0.5), 204)
  local info = child.lua_get(("vim.fn.getwininfo(%d)[1].topline"):format(win))
  eq(info, 62 - math.floor(0.5 * child.api.nvim_win_get_height(win)))
end

T["POST /scroll does nothing when no window shows the buffer"] = function()
  set_long_doc()
  child.cmd("OrgPreview")
  child.cmd("set hidden | enew")
  local before = child.lua_get("vim.fn.getwininfo(vim.api.nvim_get_current_win())[1].topline")
  eq(scroll(2, 0.5, 0.5), 204)
  eq(child.lua_get("vim.fn.getwininfo(vim.api.nvim_get_current_win())[1].topline"), before)
end

T["POST /scroll refuses a message without numbers"] = function()
  child.cmd("OrgPreview")
  eq(select(2, H.post(URL .. "scroll", '{"index":1}')), 400)
  eq(select(2, H.post(URL .. "scroll", '{"index":"1","fraction":0,"ratio":0}')), 400)
end

T["POST /scroll with an animated scroll does not scroll the page back"] = function()
  set_long_doc()
  start_preview()
  -- mini.animate turns the new view into steps; each step is a WinScrolled.
  child.lua([[
    require('mini.animate').setup({ scroll = { timing = require('mini.animate').gen_timing.linear({ duration = 200, unit = 'total' }) } })
    _G.redraws = vim.uv.new_timer()
    _G.redraws:start(0, 10, vim.schedule_wrap(function() vim.cmd('redraw') end))
  ]])
  local events, proc = sync_stream()
  vim.wait(300)
  local n = #events()
  eq(scroll(2, 0.5, 0.5), 204)
  -- The page leads until the view has rested for 500 ms.
  vim.wait(900)
  child.lua("_G.redraws:stop()")
  local scrolled = {}
  for i = n + 1, #events() do
    if events()[i].scroll ~= false then
      scrolled[#scrolled + 1] = events()[i]
    end
  end
  eq(scrolled, {})
  -- Once the page no longer leads, a move in Neovim scrolls it again.
  set_cursor(5)
  vim.wait(2000, function()
    local last = events()[#events()]
    return last.index == 1 and last.scroll == nil
  end)
  proc:kill()
  eq(events()[#events()].scroll, nil)
end

T["POST /scroll with an animation longer than the page's lead does not scroll the page back"] = function()
  set_long_doc()
  start_preview()
  child.lua([[
    require('mini.animate').setup({ scroll = { timing = require('mini.animate').gen_timing.linear({ duration = 1000, unit = 'total' }) } })
    _G.redraws = vim.uv.new_timer()
    _G.redraws:start(0, 10, vim.schedule_wrap(function() vim.cmd('redraw') end))
  ]])
  local events, proc = sync_stream()
  vim.wait(300)
  local n = #events()
  eq(scroll(2, 0.5, 0.5), 204)
  vim.wait(1800)
  child.lua("_G.redraws:stop()")
  proc:kill()
  local scrolled = {}
  for i = n + 1, #events() do
    if events()[i].scroll ~= false then
      scrolled[#scrolled + 1] = events()[i]
    end
  end
  eq(scrolled, {})
end

T["POST /scroll does not push the cursor back to the page"] = function()
  set_long_doc()
  start_preview()
  child.cmd("set scrolloff=3")
  local events, proc = sync_stream()
  vim.wait(300)
  local n = #events()
  -- The cursor sits on line 1 and has to follow the view.
  eq(scroll(2, 0.5, 0.5), 204)
  vim.wait(300)
  -- Only the marker moves; the page keeps its scroll position.
  eq(#events(), n + 1)
  local last = events()[n + 1]
  eq(last.scroll, false)
  local cursor = child.lua_get("vim.fn.line('.')")
  eq({ last.index, last.fraction }, { 2, (cursor - 42 + 0.5) / 41 })
  child.cmd("doautocmd CursorMoved")
  child.cmd("doautocmd WinScrolled")
  vim.wait(300)
  eq(#events(), n + 1)
  -- A scroll of the reader's own goes through again, with the cursor on the same
  -- line. (zt would change nothing: the cursor already sits scrolloff below the top.)
  child.cmd("normal! zb")
  child.cmd("doautocmd WinScrolled")
  vim.wait(2000, function()
    return #events() > n + 1
  end)
  proc:kill()
  eq(#events() > n + 1, true)
end

T["POST /scroll counts a closed fold as one row below the view"] = function()
  set_long_doc()
  child.cmd("OrgPreview")
  child.cmd("set scrolloff=3 foldmethod=manual")
  child.cmd("40,60fold")
  child.api.nvim_win_set_cursor(0, { 62, 0 })
  -- Line 30 goes five rows down. The fold and the lines after it fill the
  -- rest of the window, so the cursor on line 62 is in view.
  eq(scroll(1, 29 / 41, 5.5 / child.api.nvim_win_get_height(0)), 204)
  eq(view(), { 25, 62 })
end

T["POST /scroll counts a closed fold as one row above the target"] = function()
  set_long_doc()
  child.cmd("OrgPreview")
  child.cmd("set scrolloff=0 foldmethod=manual")
  child.cmd("40,60fold")
  child.api.nvim_win_set_cursor(0, { 62, 0 })
  -- Line 62 goes four rows down: line 61, the fold, lines 39 and 38 lie above.
  eq(scroll(2, 20 / 41, 4.5 / child.api.nvim_win_get_height(0)), 204)
  eq(view(), { 38, 62 })
end

local function select_text(index, fraction, text)
  return select(2, H.post(URL .. "select", vim.json.encode({ index = index, fraction = fraction, text = text })))
end

local function set_markup_doc()
  child.lua([==[vim.api.nvim_buf_set_lines(0, 0, -1, false, {
    '* One', 'plain words', 'This has *bold word* and a [[https://x.org][link text]] here',
    '* Two', 'plain words',
  })]==])
end

T["POST /select with an animated scroll leaves the page's marker where it put it"] = function()
  set_long_doc()
  start_preview()
  child.lua([[
    require('mini.animate').setup({ scroll = { timing = require('mini.animate').gen_timing.linear({ duration = 200, unit = 'total' }) } })
    _G.redraws = vim.uv.new_timer()
    _G.redraws:start(0, 10, vim.schedule_wrap(function() vim.cmd('redraw') end))
  ]])
  local events, proc = sync_stream()
  vim.wait(300)
  local n = #events()
  -- Far below the view: the window has to scroll, and mini.animate walks it there.
  eq(select_text(2, 0.5, "two 20"), 204)
  vim.wait(600)
  child.lua("_G.redraws:stop()")
  -- After the lead, the view the animation ended in is the one the guard knows.
  child.cmd("doautocmd WinScrolled")
  vim.wait(300)
  proc:kill()
  eq(child.lua_get("vim.fn.line('.')"), 62)
  eq(vim.list_slice(events(), n + 1), {})
end

T["POST /select sets line and column through markup"] = function()
  set_markup_doc()
  child.cmd("OrgPreview")
  eq(select_text(1, 0.5, "bold word and a link text here"), 204)
  eq(child.lua_get("vim.api.nvim_win_get_cursor(0)"), { 3, 10 })
end

T["POST /select picks the match in the section the anchor names"] = function()
  set_markup_doc()
  child.cmd("OrgPreview")
  eq(select_text(2, 0.5, "plain words"), 204)
  eq(child.lua_get("vim.api.nvim_win_get_cursor(0)"), { 5, 0 })
end

T["POST /select falls back to the anchor's line"] = function()
  set_markup_doc()
  child.cmd("OrgPreview")
  eq(select_text(1, 0.7, "not in the file"), 204)
  eq(child.lua_get("vim.api.nvim_win_get_cursor(0)"), { 3, 0 })
end

T["POST /select opens the buffer when no window shows it"] = function()
  set_markup_doc()
  child.cmd("OrgPreview")
  local buf = child.api.nvim_get_current_buf()
  child.cmd("set hidden | enew")
  eq(select_text(1, 0.5, "bold word"), 204)
  eq(child.api.nvim_get_current_buf(), buf)
  eq(child.lua_get("vim.api.nvim_win_get_cursor(0)"), { 3, 10 })
end

T["POST /select adds the jump to the jumplist"] = function()
  set_markup_doc()
  child.cmd("OrgPreview")
  eq(select_text(1, 0.5, "bold word"), 204)
  child.cmd("normal! \15")
  eq(child.lua_get("vim.api.nvim_win_get_cursor(0)[1]"), 1)
end

T["POST /select does not push the cursor back to the page"] = function()
  set_markup_doc()
  start_preview()
  local events, proc = sync_stream()
  vim.wait(300)
  local n = #events()
  eq(select_text(1, 0.5, "bold word"), 204)
  child.cmd("doautocmd CursorMoved")
  vim.wait(300)
  proc:kill()
  eq(#events(), n)
end

T["POST /scroll and /select are ignored while sync is off"] = function()
  set_long_doc()
  child.cmd("OrgPreview")
  child.lua("require('org-preview').toggle_sync()")
  eq(scroll(2, 0.5, 0.5), 204)
  eq(view(), { 1, 1 })
  eq(select_text(2, 0.5, "two 20"), 204)
  eq(child.lua_get("vim.api.nvim_win_get_cursor(0)"), { 1, 0 })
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

T["asset paths the page does not link are refused"] = function()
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

T["linked images in a sibling folder are served until the link goes"] = function()
  local base, note = asset_tree(false)
  vim.fn.writefile({ "[[../../outside/secret.png]]" }, note)
  preview(note)
  local codes = { asset_code("../../outside/secret.png"), asset_code("pic.png") }
  child.api.nvim_buf_set_lines(0, 0, -1, false, { "no image" })
  vim.wait(3000, function()
    return H.get(URL):find("<img", 1, true) == nil
  end)
  codes[3] = asset_code("../../outside/secret.png")
  vim.fn.delete(base, "rf")
  eq(codes, { 200, 403, 403 })
end

T["a page kept after a switch to a note that fails keeps its title and images"] = function()
  local base, note = asset_tree(true)
  preview(note)
  child.lua("require('org-preview').opts.backend = { cmd = { 'sh', '-c', 'exit 3' } }")
  local other = base .. "/outside/other.org"
  vim.fn.writefile({ "other" }, other)
  child.cmd("edit " .. other)
  local body
  vim.wait(3000, function()
    body = H.get(URL)
    return body:find("org-preview-banner", 1, true) ~= nil
  end)
  local code = asset_code("pic.png")
  vim.fn.delete(base, "rf")
  eq(body:find("org-preview-banner", 1, true) ~= nil, true)
  eq(body:match("<title>(.-)</title>"):find("note.org", 1, true) ~= nil, true)
  eq(code, 200)
end

return T
