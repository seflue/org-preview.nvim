local H = require("tests.helpers")
local eq = MiniTest.expect.equality
local child = H.new_child()
local PORT = H.free_port()
local URL = "http://127.0.0.1:" .. PORT .. "/"
local FAKE_BIN = vim.fn.fnamemodify("tests/fixtures/bin", ":p"):gsub("/$", "")
local LOG = vim.fn.tempname()
local GATE = vim.fn.tempname() -- the fake d2 holds GATE runs until it exists
local DIR -- directory of the previewed note, new for each case

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      if vim.fn.executable("pandoc") == 0 then
        MiniTest.skip("pandoc not installed")
      end
      H.restart(child)
      child.cmd("runtime plugin/org-preview.lua")
      DIR = vim.fn.tempname()
      vim.fn.mkdir(DIR, "p")
      vim.fn.delete(LOG)
      vim.fn.delete(GATE)
      child.lua(
        [[
        local bin, log, port, gate = ...
        vim.env.PATH = bin .. ":" .. vim.env.PATH
        vim.env.FAKE_D2_LOG = log
        vim.env.FAKE_D2_GATE = gate
        require('org-preview').setup({ open = false, port = port, debounce_ms = 50 })
      ]],
        { FAKE_BIN, LOG, PORT, GATE }
      )
    end,
    post_case = function()
      vim.fn.writefile({}, GATE)
      child.lua("require('org-preview').stop()")
      vim.fn.delete(DIR, "rf")
    end,
    post_once = child.stop,
  },
})

--- Write lines to DIR/<name>, open it and start the preview; returns the
--- page once it shows want.
local function preview(lines, want, name)
  local path = DIR .. "/" .. (name or "note.org")
  vim.fn.writefile(lines, path)
  child.cmd("edit " .. path)
  child.cmd("OrgPreview")
  local body
  vim.wait(5000, function()
    body = H.get(URL)
    return body:find(want, 1, true) ~= nil
  end)
  return body
end

--- Replace the buffer, re-render, and wait until the page holds want.
local function edit(lines, want)
  child.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, ...)", { lines })
  child.cmd("doautocmd TextChanged")
  local body
  vim.wait(5000, function()
    body = H.get(URL)
    return body:find(want, 1, true) ~= nil
  end)
  return body
end

-- The id of a d2 block with this source in a note in DIR.
local function id_of(source)
  local text = vim.uv.fs_realpath(DIR) .. "\n" .. source
  return vim.trim(vim.system({ "sha1sum" }, { stdin = text }):wait().stdout:match("^%x+"))
end

-- Hashes of the d2 diagrams on the page, in order.
local function hashes(body)
  local list = {}
  for h in body:gmatch('data%-d2="(%x+)"') do
    list[#list + 1] = h
  end
  return list
end

local function json(body)
  return vim.json.decode(body, { luanil = { object = true } })
end

-- Collects the d2 events of the page's event stream as they arrive.
local function d2_stream()
  local chunks = {}
  local proc = vim.system({ "curl", "-s", "-N", "-m", "8", URL .. "events" }, {
    text = true,
    stdout = function(_, data)
      chunks[#chunks + 1] = data
    end,
  })
  -- The stream opens with the replayed mermaid style.
  vim.wait(3000, function()
    return #chunks > 0
  end)
  return function()
    local events = {}
    for data in table.concat(chunks):gmatch("event: d2\ndata: (%b{})\n\n") do
      events[#events + 1] = vim.json.decode(data)
    end
    return events
  end,
    proc
end

--- GET boards.json until it is no longer 202.
local function boards(hash, scheme)
  local body, code
  vim.wait(5000, function()
    body, code = H.get(URL .. ("d2/%s/%s/boards.json"):format(hash, scheme or "light"))
    return code ~= 202
  end, 50)
  return body, code
end

T["a d2 block is rendered through the d2 routes"] = function()
  local page = preview({ "* Diagram", "#+begin_src d2", "a -> b", "#+end_src" }, 'data-d2="')
  -- Tabs as for mermaid; the preview pane carries the hash, the code tab not.
  eq(page:find('class="org-preview-tabs"', 1, true) ~= nil, true)
  local found = hashes(page)
  -- The org reader keeps the block's last line break.
  eq(found, { id_of("a -> b\n") })
  local events, proc = d2_stream()
  local _, code = H.get(URL .. "d2/" .. found[1] .. "/light/boards.json")
  eq(code, 202)
  vim.wait(5000, function()
    return #events() > 0
  end)
  proc:kill()
  eq(events()[1], { hash = found[1], scheme = "light" })
  local body
  body, code = H.get(URL .. "d2/" .. found[1] .. "/light/boards.json")
  eq(code, 200)
  eq(json(body), { { id = "/", path = "index" } })
  local svg
  svg, code = H.get(URL .. "d2/" .. found[1] .. "/light/index.svg", { "-D", "-" })
  eq(code, 200)
  eq(svg:find("Content-Type: image/svg+xml\n", 1, true) ~= nil, true)
  eq(svg:find("Content-Security-Policy: sandbox\n", 1, true) ~= nil, true)
  eq(svg:find("X-Content-Type-Options: nosniff\n", 1, true) ~= nil, true)
  eq(svg:find("<text>fake</text>", 1, true) ~= nil, true)
end

--- Open a note with one d2 block of these lines and return its hash.
local function diagram(lines, name)
  local doc = { "#+begin_src d2" }
  vim.list_extend(doc, lines)
  doc[#doc + 1] = "#+end_src"
  return hashes(preview(doc, 'data-d2="', name))[1]
end

local function log_lines()
  return vim.fn.filereadable(LOG) == 1 and vim.fn.readfile(LOG) or {}
end

-- The calls the fake d2 logged: { cwd, args }.
local function calls()
  local list = {}
  for _, line in ipairs(log_lines()) do
    local cwd, args = line:match("^start %d+ %S+ cwd=(.-) args=(.*)$")
    if cwd then
      list[#list + 1] = { cwd = cwd, args = args }
    end
  end
  return list
end

T["boards.json lists every board with kind, steps in source order"] = function()
  local hash = diagram({ "# BOARDS", "x", "layers: { a }", "steps: { s2; s1 }" })
  local body, code = boards(hash)
  eq(code, 200)
  eq(json(body), {
    { id = "/", path = "index" },
    { id = "a", path = "layers/a", parent = "/", kind = "layer", name = "a" },
    { id = "s2", path = "steps/s2", parent = "/", kind = "step", name = "s2" },
    { id = "s1", path = "steps/s1", parent = "/", kind = "step", name = "s1" },
  })
  for _, board in ipairs({ "index", "layers/a", "steps/s2", "steps/s1" }) do
    local _, svg_code = H.get(URL .. ("d2/%s/light/%s.svg"):format(hash, board))
    eq(svg_code, 200)
  end
  local codes = {}
  for _, board in ipairs({ "steps/s3", "../" .. hash .. "-light/index", "boards", "layers/../index" }) do
    local _, c = H.get(URL .. ("d2/%s/light/%s.svg"):format(hash, board), { "--path-as-is" })
    codes[#codes + 1] = c
  end
  eq(codes, { 404, 404, 404, 404 })
end

T["requests during a run start no second run"] = function()
  local hash = diagram({ "GATE", "a" })
  for _ = 1, 3 do
    local _, code = H.get(URL .. "d2/" .. hash .. "/light/boards.json")
    eq(code, 202)
  end
  vim.fn.writefile({}, GATE)
  local _, code = boards(hash)
  eq(code, 200)
  eq(#calls(), 1)
end

T["at most two d2 runs go at once"] = function()
  local doc = {}
  for i = 1, 3 do
    vim.list_extend(doc, { "#+begin_src d2", "GATE " .. i, "#+end_src" })
  end
  local found = hashes(preview(doc, "GATE 3"))
  eq(#found, 3)
  for _, hash in ipairs(found) do
    H.get(URL .. "d2/" .. hash .. "/light/boards.json")
  end
  vim.wait(3000, function()
    return #calls() >= 2
  end)
  eq(#calls(), 2)
  vim.fn.writefile({}, GATE)
  for _, hash in ipairs(found) do
    local _, code = boards(hash)
    eq(code, 200)
  end
  eq(#calls(), 3)
  -- Held at the gate, the first two cannot end before it opens; the third
  -- starts only after one of them has ended.
  local kinds = vim.tbl_map(function(line)
    return line:match("^%a+")
  end, log_lines())
  eq(vim.list_slice(kinds, 1, 3), { "start", "start", "end" })
end

T["a run that takes too long is stopped with a message"] = function()
  child.lua("require('org-preview.d2').timeout_ms = 200")
  local hash = diagram({ "HANG" })
  local body, code = boards(hash)
  eq(code, 422)
  eq(body, "d2 timed out after 0.2 s")
end

T["a failing d2 run answers 422 with its message"] = function()
  local hash = diagram({ "FAIL" })
  local body, code = boards(hash)
  eq(code, 422)
  eq(body, "err: fake failure")
end

T["an edit outside the block starts no new run"] = function()
  local page = preview({ "Text before.", "#+begin_src d2", "a", "#+end_src" }, 'data-d2="')
  local hash = hashes(page)[1]
  local _, code = boards(hash)
  eq(code, 200)
  page = edit({ "Other text.", "#+begin_src d2", "a", "#+end_src" }, "Other text.")
  eq(hashes(page), { hash })
  _, code = H.get(URL .. "d2/" .. hash .. "/light/boards.json")
  eq(code, 200)
  eq(#calls(), 1)
end

T["two identical blocks cost one run"] = function()
  local doc = { "#+begin_src d2", "same", "#+end_src", "#+begin_src d2", "same", "#+end_src" }
  local found = hashes(preview(doc, 'data-d2="'))
  eq(#found, 2)
  eq(found[1], found[2])
  boards(found[1])
  local _, code = boards(found[2])
  eq(code, 200)
  eq(#calls(), 1)
end

T["without d2 the diagram answers 503"] = function()
  -- A PATH that has pandoc and nothing else.
  local only = vim.fn.tempname()
  vim.fn.mkdir(only, "p")
  vim.uv.fs_symlink(vim.fn.exepath("pandoc"), only .. "/pandoc")
  child.lua("vim.env.PATH = ...", { only })
  local hash = diagram({ "a" })
  local body, code = H.get(URL .. "d2/" .. hash .. "/light/boards.json")
  vim.fn.delete(only, "rf")
  eq({ code, body }, { 503, "d2 not installed" })
end

T["unknown diagrams, schemes and malformed hashes are 404"] = function()
  local hash = diagram({ "a" })
  local codes = {}
  for _, path in ipairs({
    "d2/" .. hash .. "/blue/boards.json",
    "d2/" .. string.rep("0", 40) .. "/light/boards.json",
    "d2/" .. hash:sub(1, 39) .. "/light/boards.json",
    "d2/" .. hash:sub(1, 39) .. "g/light/boards.json",
    "d2/" .. hash .. "/light/other.json",
  }) do
    local _, code = H.get(URL .. path)
    codes[#codes + 1] = code
  end
  eq(codes, { 404, 404, 404, 404, 404 })
end

T["the cache is gone after stop"] = function()
  local hash = diagram({ "a" })
  boards(hash)
  local dir = child.lua_get("require('org-preview.d2').dir")
  eq(vim.fn.filereadable(dir .. "/" .. hash .. ".d2"), 1)
  child.cmd("OrgPreviewStop")
  eq(vim.fn.isdirectory(dir), 0)
end

-- The arguments of the one logged call after rendering hash in scheme.
local function args_for(hash, scheme)
  local _, code = boards(hash, scheme)
  eq(code, 200)
  local list = calls()
  return list[#list].args, list[#list].cwd
end

T["d2 gets TALA and the scheme's theme by default, in the file's directory"] = function()
  local hash = diagram({ "a" })
  local light, cwd = args_for(hash, "light")
  eq(
    vim.startswith(light, "--bundle=false --scale=1 --pad=24 --layout=tala --tala-seeds=1 --theme=0 --dark-theme=0 - "),
    true
  )
  eq(vim.uv.fs_realpath(cwd), vim.uv.fs_realpath(DIR))
  local dark = args_for(hash, "dark")
  eq(
    vim.startswith(
      dark,
      "--bundle=false --scale=1 --pad=24 --layout=tala --tala-seeds=1 --theme=200 --dark-theme=200 - "
    ),
    true
  )
end

T["d2 runs in the shown file's directory while another file cannot render"] = function()
  local hash = diagram({ "a" })
  child.lua("require('org-preview').opts.backend = { cmd = { 'sh', '-c', 'exit 3' } }")
  vim.fn.mkdir(DIR .. "/sub")
  vim.fn.writefile({ "other" }, DIR .. "/sub/other.org")
  child.cmd("edit " .. DIR .. "/sub/other.org")
  local body
  vim.wait(5000, function()
    body = H.get(URL)
    return body:find("org-preview-banner", 1, true) ~= nil
  end)
  eq(body:find("org-preview-banner", 1, true) ~= nil, true)
  local _, cwd = args_for(hash, "dark")
  eq(vim.uv.fs_realpath(cwd), vim.uv.fs_realpath(DIR))
end

T["the same block in two directories is two diagrams"] = function()
  local first = diagram({ "x: @part" })
  eq(select(2, args_for(first)), vim.uv.fs_realpath(DIR))
  vim.fn.mkdir(DIR .. "/sub")
  vim.fn.writefile({ "* Second", "#+begin_src d2", "x: @part", "#+end_src" }, DIR .. "/sub/note.org")
  child.cmd("edit " .. DIR .. "/sub/note.org")
  local body
  vim.wait(5000, function()
    body = H.get(URL)
    return body:find("Second", 1, true) ~= nil
  end)
  local second = hashes(body)[1]
  eq(second ~= first, true)
  eq(select(2, args_for(second)), vim.uv.fs_realpath(DIR .. "/sub"))
end

T["saving a d2 file renders the diagrams with imports again"] = function()
  local doc = { "#+begin_src d2", "FAIL: @part", "#+end_src", "#+begin_src d2", "plain", "#+end_src" }
  local before, plain = unpack(hashes(preview(doc, 'data-d2="')))
  eq(select(2, boards(before)), 422)
  child.cmd("split " .. DIR .. "/part.d2")
  child.cmd("write")
  local after, plain_after
  vim.wait(5000, function()
    after, plain_after = unpack(hashes(H.get(URL)))
    return after ~= before
  end)
  eq(after ~= before, true)
  eq(plain_after, plain)
  boards(after)
  eq(#calls(), 2)
end

T["the diagram's d2-config wins over the defaults"] = function()
  local hash = diagram({ "vars: {", "  d2-config: {", "    layout-engine: elk", "    theme-id: 300", "  }", "}", "a" })
  eq(vim.startswith(args_for(hash, "light"), "--bundle=false --scale=1 --pad=24 --theme=300 --dark-theme=300 - "), true)
  eq(vim.startswith(args_for(hash, "dark"), "--bundle=false --scale=1 --pad=24 --theme=300 --dark-theme=300 - "), true)
  hash = diagram({ "vars: { d2-config: { dark-theme-id: 201 } }", "b" }, "other.org")
  eq(args_for(hash, "light"):find("--theme=0 --dark-theme=0 ", 1, true) ~= nil, true)
  eq(args_for(hash, "dark"):find("--theme=201 --dark-theme=201 ", 1, true) ~= nil, true)
  hash = diagram({ "vars: { d2-config: { pad: 60 } }", "c" }, "third.org")
  eq(args_for(hash, "light"):find("--pad", 1, true), nil)
  for i, config in ipairs({ "vars.d2-config: { pad: 0 }", "vars: { d2-config.pad: 0 }", "vars.d2-config.pad: 0" }) do
    hash = diagram({ config, "c" }, "form" .. i .. ".org")
    eq({ config, args_for(hash, "light"):find("--pad", 1, true) }, { config })
  end
end

T["d2 blocks render in markdown buffers"] = function()
  local page = preview({ "# Diagram", "", "```d2", "a -> b", "```" }, 'data-d2="', "note.md")
  local hash = hashes(page)[1]
  -- The markdown reader drops the last line break.
  eq(hash, id_of("a -> b"))
  local _, code = boards(hash)
  eq(code, 200)
end

T["checkhealth reports d2"] = function()
  child.cmd("checkhealth org-preview")
  local text = table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  eq(text:find("d2 0.10.0 found", 1, true) ~= nil, true)
end

T["locate"] = MiniTest.new_set()

local source = table.concat({
  "vars: { d2-config: { pad: 10 } }",
  "house: House {",
  "  kitchen -> stove: heats",
  "  kitchen.style.fill: red",
  "  'odd.name': |md a -> { b | {",
  "    shape: circle",
  "  }",
  "  kitchen -> _.guest",
  "",
  "}",
  "guest -> house.kitchen <- cook: orders # ask",
  "(guest -> house.kitchen)[0].style.stroke: blue",
  "layers: {",
  "  store: {",
  "    shelf",
  "    steps: { one: { box -- shelf } }",
  "  }",
  "}",
  "scenarios.night: { moon }",
}, "\n")

-- What the source draws where `text` starts.
local function at(text)
  local board, parts = require("org-preview.d2").locate(source, (assert(source:find(text, 1, true))))
  return { board, parts }
end

T["locate"]["names shapes from the top of the board, with their properties"] = function()
  eq(at("house: House"), { "/", { { path = { "house" } } } })
  eq(at("kitchen.style"), { "/", { { path = { "house", "kitchen", "style", "fill" } } } })
  eq(at("shape: circle"), { "/", { { path = { "house", "odd.name", "shape" } } } })
  eq(at("}\nguest"), { "/", { { path = { "house" } } } })
end

T["locate"]["names every connection of a line by its ends"] = function()
  eq(at("kitchen -> stove"), { "/", { { from = { "house", "kitchen" }, to = { "house", "stove" } } } })
  eq(at("heats"), at("kitchen -> stove"))
  eq(at("kitchen -> _"), { "/", { { from = { "house", "kitchen" }, to = { "guest" } } } })
  eq(at("orders"), {
    "/",
    {
      { from = { "guest" }, to = { "house", "kitchen" } },
      { from = { "house", "kitchen" }, to = { "cook" } },
    },
  })
  eq(at("(guest"), { "/", { { from = { "guest" }, to = { "house", "kitchen" } } } })
end

T["locate"]["names the board the cursor is in"] = function()
  eq(at("store"), { "store", {} })
  eq(at("shelf"), { "store", { { path = { "shelf" } } } })
  eq(at("one"), { "store/one", {} })
  eq(at("box"), { "store/one", { { from = { "box" }, to = { "shelf" } } } })
  eq(at("moon"), { "night", { { path = { "moon" } } } })
end

T["locate"]["reads quotes, escapes and substitutions as d2 does"] = function()
  local text = [[
a: Bob's box {
  inner
}
5" disk -> Bob's phone: it's "on"
"say \"hi\"" -> 'it''s'
a\.b -> x
b: ${name} {
  deep
}]]
  local function parts(what)
    local _, found = require("org-preview.d2").locate(text, (assert(text:find(what, 1, true))))
    return found
  end
  eq(parts("inner"), { { path = { "a", "inner" } } })
  eq(parts("5"), { { from = { '5" disk' }, to = { "Bob's phone" } } })
  eq(parts('"say'), { { from = { 'say "hi"' }, to = { "it's" } } })
  eq(parts("a\\.b"), { { from = { "a.b" }, to = { "x" } } })
  eq(parts("deep"), { { path = { "b", "deep" } } })
end

T["locate"]["leaves the board alone on attributes of the top board"] = function()
  for _, text in ipairs({ "grid-columns: 2", "style.fill: red", "shape: sequence_diagram" }) do
    eq({ require("org-preview.d2").locate(text, 1) }, { nil, {} })
  end
end

T["locate"]["names nothing where nothing is drawn"] = function()
  for _, text in ipairs({ "pad", "# ask", "layers", "}\nscenarios" }) do
    eq({ text, at(text) }, { text, { nil, {} } })
  end
end

return T
