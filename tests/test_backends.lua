local H = require("tests.helpers")
local eq = MiniTest.expect.equality
local backends = require("org-preview.backends")
local child = H.new_child()
local PORT = 5613
local URL = "http://127.0.0.1:" .. PORT .. "/"

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      H.restart(child)
    end,
    post_case = function()
      child.lua("require('org-preview').stop()")
    end,
    post_once = child.stop,
  },
})

T["unknown backend name errors with a clear message"] = function()
  MiniTest.expect.error(function()
    backends.get("nope")
  end, "unknown backend")
  MiniTest.expect.error(function()
    backends.get({})
  end, "unknown backend")
end

T["missing command is reported through the callback"] = function()
  local got
  backends.run({ cmd = { "org-preview-no-such-binary" } }, { "* x" }, function(html, err)
    got = { html, err }
  end)
  vim.wait(2000, function()
    return got ~= nil
  end)
  eq(got[1], nil)
  eq(got[2]:find("cannot run org-preview-no-such-binary", 1, true) ~= nil, true)
end

--- Run the builtin pandoc backend synchronously; returns html with
--- pandoc's line wrapping folded to single spaces, and err.
local function pandoc(lines, cwd, opts)
  if vim.fn.executable("pandoc") == 0 then
    MiniTest.skip("pandoc not installed")
  end
  local got
  backends.run(backends.get("pandoc", opts), lines, function(html, err)
    got = { html, err }
  end, cwd)
  vim.wait(5000, function()
    return got ~= nil
  end)
  return got[1] and (got[1]:gsub("%s+", " ")), got[2]
end

T["pandoc leaves math as TeX for KaTeX"] = function()
  local html = pandoc({ "$x^2$ and \\[ a=b \\]" })
  eq(html:find('<span class="math inline">x^2</span>', 1, true) ~= nil, true)
  eq(html:find('<span class="math display">%s*a=b%s*</span>') ~= nil, true)
end

T["pandoc uses typographic quotes and dashes"] = function()
  local html = pandoc({ '"quoted" -- dash' })
  eq(html:find("“quoted” – dash", 1, true) ~= nil, true)
end

T["pandoc marks the priority cookie of a heading"] = function()
  local html = pandoc({ "* TODO [#A] Task", "* [#B] Plain", "Text [#C] stays." })
  eq(
    html:find('<span class="todo TODO">TODO</span> <span class="priority" data-priority="A">A</span> Task', 1, true)
      ~= nil,
    true
  )
  eq(html:find('<span class="priority" data-priority="B">B</span> Plain', 1, true) ~= nil, true)
  eq(html:find("Text [#C] stays.", 1, true) ~= nil, true)
end

T["pandoc marks org links for Neovim, web links stay plain"] = function()
  local html = pandoc({
    "[[file:other.org]] [[file:other.org::*Sec]] [[./notes.md][md]] [[other.org::42]] [[x.org::#cid][c]]",
    "[[id:abc-123][byid]] [[*Intro]] [[shell:ls]]",
    "[[https://example.org][web]] [[#cid][anchor]]",
  })
  for _, want in ipairs({
    '<a href="other.org" data-org-link="file:other.org">',
    '<a href="other.org::*Sec" data-org-link="file:other.org::*Sec">',
    '<a href="./notes.md" data-org-link="file:./notes.md">md</a>',
    '<a href="other.org::42" data-org-link="file:other.org::42">',
    'data-org-link="file:x.org::#cid"',
    '<a href="id:abc-123" data-org-link="id:abc-123">byid</a>',
    '<a href="#" data-org-link="*Intro">*Intro</a>',
    -- Marked too, so the refusal happens in one place: the server.
    '<a href="shell:ls" data-org-link="shell:ls">',
    '<a href="https://example.org">web</a>',
    '<a href="#cid">anchor</a>',
  }) do
    eq({ want, html:find(want, 1, true) ~= nil }, { want, true })
  end
end

T["pandoc renders markdown buffers as GitHub markdown, links marked"] = function()
  local html = pandoc(
    {
      "# Title",
      "",
      "[other](other.md) [web](https://x.org) [sec](my%20note.md#setup)",
      "",
      "- [ ] task",
    },
    nil,
    {
      filetype = "markdown",
    }
  )
  eq(html:find('data-org-link="file:my note.md"', 1, true) ~= nil, true)
  eq(html:find("<h1[^>]*>Title</h1>") ~= nil, true)
  eq(html:find('<a href="other.md" data-org-link="file:other.md">other</a>', 1, true) ~= nil, true)
  eq(html:find('<a href="https://x.org">web</a>', 1, true) ~= nil, true)
  eq(html:find('type="checkbox"', 1, true) ~= nil, true)
end

T["pandoc keeps underscores in words, braced subscripts still render"] = function()
  local html = pandoc({ "move agenda_item_spec and H_{2}O" })
  eq(html:find("move agenda_item_spec and H<sub>2</sub>O", 1, true) ~= nil, true)
end

T["pandoc follows a sub/superscript option set in the file"] = function()
  local html = pandoc({ "#+OPTIONS: ^:t", "", "move agenda_item_spec" })
  eq(html:find("agenda<sub>item</sub>", 1, true) ~= nil, true)
end

T["pandoc adds no org option to markdown buffers"] = function()
  eq(backends.get("pandoc", { filetype = "markdown" }).prelude, nil)
  eq(backends.builtin.pandoc.prelude ~= nil, true)
end

T["custom backends render org only"] = function()
  MiniTest.expect.error(function()
    backends.get({ cmd = { "cat" } }, { filetype = "markdown" })
  end, "markdown")
end

T["pandoc resolves citations against a bibliography next to the file"] = function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile(
    { "@book{knuth84, author = {Donald Knuth}, title = {The TeXbook}, year = {1984}}" },
    dir .. "/refs.bib"
  )
  local html, err = pandoc({ "#+bibliography: refs.bib", "See [cite:@knuth84]." }, dir)
  vim.fn.delete(dir, "rf")
  eq(err, nil)
  eq(html:find("(Knuth 1984)", 1, true) ~= nil, true)
  eq(html:find("The TeXbook", 1, true) ~= nil, true)
end

T["pandoc passes a configured CSL style"] = function()
  local cmd = backends.get("pandoc", { csl = "/styles/ieee.csl" }).cmd
  eq(table.concat(cmd, " "):find("--csl /styles/ieee.csl", 1, true) ~= nil, true)
  -- The builtin itself stays untouched for the next call.
  eq(table.concat(backends.get("pandoc").cmd, " "):find("--csl", 1, true), nil)
end

T["render-function backend serves its fragment end to end"] = function()
  child.lua(([[
    require('org-preview').setup({
      open = false, port = %d, debounce_ms = 50, css = { 'x.css' },
      backend = { render = function(lines, cb) cb('<p id="custom">' .. #lines .. ' lines</p>') end },
    })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'a', 'b', 'c' })
    require('org-preview').start()
  ]]):format(PORT))
  local body, code
  vim.wait(3000, function()
    body, code = H.get(URL)
    return code == 200 and body:find("custom", 1, true) ~= nil
  end)
  eq(code, 200)
  eq(body:find('<p id="custom">3 lines</p>', 1, true) ~= nil, true)
  eq(body:find('<link rel="stylesheet" href="x.css">', 1, true) ~= nil, true)
end

T["automatic port is kept across stop/start and toggle"] = function()
  child.lua([[
    require('org-preview').setup({
      open = false, port = 0, backend = { render = function(_, cb) cb('<p>x</p>') end },
    })
    require('org-preview').start()
  ]])
  local url = child.lua_get("require('org-preview').url()")
  eq(url:match("^http://127%.0%.0%.1:(%d+)/$") ~= nil, true)
  eq(url:match(":0/$"), nil)
  child.lua("require('org-preview').stop()")
  child.lua("require('org-preview').start()")
  eq(child.lua_get("require('org-preview').url()"), url)
  child.lua("require('org-preview').toggle()") -- running -> stopped
  eq(child.lua_get("require('org-preview.server').running()"), false)
  child.lua("require('org-preview').toggle()") -- stopped -> running, same port
  eq(child.lua_get("require('org-preview').url()"), url)
  local body = H.get(url)
  eq(body:find("<p>x</p>", 1, true) ~= nil, true)
end

return T
