local H = require("tests.helpers")
local eq = MiniTest.expect.equality
local backends = require("org-preview.backends")
local child = H.new_child()
local PORT = H.free_port()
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

-- Fails on any input holding BAD, with pandoc's kind of message; echoes
-- the input otherwise.
local strict = {
  cmd = {
    "sh",
    "-c",
    'in=$(cat); case $in in *BAD*) printf \'[WARNING] noise\\nError at "_chunk" (line 2, column 1):\\nunexpected end of input\\n\' >&2; exit 64;; esac; printf %s "$in"',
  },
}

--- Run a backend synchronously; returns { html, err, problems }.
local function run(backend, lines, alive)
  local got
  backends.run(backend, lines, function(...)
    got = { ... }
  end, nil, alive)
  vim.wait(5000, function()
    return got ~= nil
  end)
  return got
end

T["a failed render names the first line the backend cannot read"] = function()
  local got = run(strict, { "fine", "fine", "a BAD line", "fine", "BAD again" })
  eq(got[1], nil)
  eq(got[3], { { line = 3, message = "unexpected end of input" } })
end

-- A backend with a read command: both log to a file, full renders as F and
-- reads as R. The full command also fails on LATE, which reading accepts.
local function with_read(log)
  local script = 'in=$(cat); printf %s "$1" >>"$2"; case $in in *BAD*) echo bad >&2; exit 64;; esac; '
  return {
    cmd = {
      "sh",
      "-c",
      script .. 'case $in in *LATE*) echo late >&2; exit 1;; esac; printf %s "$in"',
      "sh",
      "F",
      log,
    },
    read = { "sh", "-c", script, "sh", "R", log },
  }
end

T["the search for a line only reads, it does not render"] = function()
  local log = vim.fn.tempname()
  local lines = vim.split(("fine "):rep(64), " ", { trimempty = true })
  lines[60] = "BAD"
  local got = run(with_read(log), lines)
  eq(got[3], { { line = 60, message = "bad" } })
  local calls = table.concat(vim.fn.readfile(log))
  eq(select(2, calls:gsub("F", "")), 1)
end

T["a line that reads but does not render is found all the same"] = function()
  local got = run(with_read(vim.fn.tempname()), { "fine", "fine", "a LATE line", "fine" })
  eq(got[3], { { line = 3, message = "late" } })
end

T["a failure that no line causes names no line"] = function()
  local broken = { cmd = { "sh", "-c", "cat >/dev/null; echo 'no template' >&2; exit 1" } }
  local got = run(broken, { "fine", "fine", "fine" })
  eq(got[2]:find("no template", 1, true) ~= nil, true)
  eq(got[3], nil)
  got = run(broken, {})
  eq(got[2]:find("no template", 1, true) ~= nil, true)
  eq(got[3], nil)
end

T["a render gives up after defusing ten lines"] = function()
  local fixable = vim.tbl_extend("force", strict, {
    defuse = function()
      return "fine"
    end,
  })
  local lines = {}
  for i = 1, 12 do
    lines[i] = "BAD"
  end
  local got = run(fixable, lines)
  eq(got[1], nil)
  eq(#got[3], 10)
end

T["an edit and a stop end a render that hangs"] = function()
  local log = vim.fn.tempname()
  local function running()
    local pids = vim.fn.filereadable(log) == 1 and vim.fn.readfile(log) or {}
    return #pids, #vim.tbl_filter(function(pid)
      return vim.uv.kill(tonumber(pid), 0) == 0
    end, pids)
  end
  local function settles(started, alive)
    return vim.wait(3000, function()
      return vim.deep_equal({ running() }, { started, alive })
    end)
  end
  child.lua(([[
    require('org-preview').setup({ open = false, port = %d, debounce_ms = 20, sync = false,
      backend = { cmd = { 'sh', '-c', 'echo $$ >>"$1"; exec sleep 30', 'sh', %q } } })
    vim.bo.filetype = 'org'
    require('org-preview').start()
  ]]):format(PORT, log))
  eq(settles(1, 1), true)
  child.api.nvim_buf_set_lines(0, 0, -1, false, { "one" })
  child.cmd("doautocmd TextChanged")
  eq(settles(2, 1), true)
  child.lua("require('org-preview').stop()")
  eq(settles(2, 0), true)
end

T["a render that succeeds reports no problems"] = function()
  local got = run(strict, { "fine" })
  eq(got[1], "fine")
  eq(got[3], nil)
end

T["cancel ends the running command and reports nothing"] = function()
  local pidfile = vim.fn.tempname()
  local called = false
  local cancel = backends.run(
    { cmd = { "sh", "-c", 'echo $$ >"$1"; exec sleep 30', "sh", pidfile } },
    { "x" },
    function()
      called = true
    end
  )
  local pid
  vim.wait(2000, function()
    pid = vim.fn.filereadable(pidfile) == 1 and tonumber(vim.fn.readfile(pidfile)[1])
    return pid ~= nil and pid ~= false
  end)
  eq(vim.uv.kill(pid, 0), 0)
  cancel()
  local gone = vim.wait(2000, function()
    return vim.uv.kill(pid, 0) ~= 0
  end)
  eq({ gone, called }, { true, false })
  -- Once more, with nothing left to end.
  cancel()
end

T["a cancelled search reports nothing"] = function()
  local calls = 0
  local got
  backends.run(
    strict,
    { "BAD", "fine", "fine", "fine" },
    function(...)
      got = { ... }
    end,
    nil,
    function()
      calls = calls + 1
      return calls == 1
    end
  )
  vim.wait(500, function()
    return got ~= nil
  end)
  eq(got, nil)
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

T["pandoc wraps a table in a scroll box"] = function()
  local html = pandoc({ "| a | b |", "|---+---|", "| 1 | 2 |" })
  eq(html:find('<div class="org-preview-table"> <table>', 1, true) ~= nil, true)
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

-- Positions of the tab wrapper, its preview pane and its code pane, or nil.
local function tabs(html)
  local wrapper = html:find('<div class="org-preview-tabs" data-tab="preview" data-wrap="on">', 1, true)
  local preview = html:find('<div class="org-preview-preview">', 1, true)
  local code = html:find('<div class="org-preview-code">', 1, true)
  return wrapper, preview, code
end

T["pandoc shows markup src blocks as a preview, the code on a second tab"] = function()
  for lang, snippet in pairs({
    markdown = "Some **bold**",
    md = "Some **bold**",
    gfm = "Some **bold**",
    org = "Some *bold*",
    asciidoc = "Some *bold*",
    adoc = "Some *bold*",
    rst = "Some **bold**",
  }) do
    local html = pandoc({ "#+begin_src " .. lang, snippet, "#+end_src" })
    local wrapper, preview, code = tabs(html)
    eq({ lang, wrapper ~= nil }, { lang, true })
    local rendered = html:find("<p>Some <strong>bold</strong></p>", 1, true)
    eq({ lang, wrapper < preview, preview < rendered, rendered < code }, { lang, true, true, true })
    -- The code tab keeps the block as pandoc writes it, highlighted where
    -- pandoc knows the language.
    eq({ lang, html:find('<pre class="[^"]-%f[%w]' .. lang .. '">', code) ~= nil }, { lang, true })
  end
end

T["pandoc gives a block with tabs buttons for both tabs and for wrapping"] = function()
  local html = pandoc({ "#+begin_src markdown", "x", "#+end_src" })
  local wrapper, preview = tabs(html)
  local bar = html:find(
    '<div class="org-preview-tabbar">'
      .. '<button type="button" data-tab="preview">Preview</button>'
      .. '<button type="button" data-tab="code">Code</button>'
      .. '<button type="button" class="org-preview-wrap">Wrap</button></div>',
    1,
    true
  )
  eq(bar ~= nil and wrapper < bar and bar < preview, true)
end

T["pandoc leaves src blocks without a preview as they are"] = function()
  local html = pandoc({ "#+begin_src lua", "local x = 1", "#+end_src" })
  eq(tabs(html), nil)
  eq(html:find('<pre class="sourceCode lua">', 1, true) ~= nil, true)
end

T["pandoc shows markdown fences in markdown buffers as a preview too"] = function()
  local html = pandoc({ "```markdown", "Some **bold**", "```" }, nil, { filetype = "markdown" })
  eq(tabs(html) ~= nil, true)
  eq(html:find("<p>Some <strong>bold</strong></p>", 1, true) ~= nil, true)
end

T["pandoc puts a mermaid block on both tabs, for the diagram and the code"] = function()
  local html = pandoc({ "#+begin_src mermaid", "graph LR; A-->B", "#+end_src" })
  local _, preview, code = tabs(html)
  -- A pandoc whose highlighter knows mermaid adds sourceCode; release
  -- builds do not.
  local diagram = html:find('<pre class="[%w ]*mermaid">', preview)
  eq(diagram ~= nil and diagram < code, true)
  eq(html:find('<pre class="[%w ]*mermaid">', code) ~= nil, true)
end

T["pandoc keeps headings of a previewed snippet out of the TOC and the anchors"] = function()
  local html = pandoc({ "* Top", "#+begin_src markdown", "# Inner", "#+end_src" })
  eq(html:find('<h1 class="unlisted">Inner</h1>', 1, true) ~= nil, true)
  eq(html:find("toc-inner", 1, true), nil)
  eq(html:find('id="inner"', 1, true), nil)
end

T["pandoc shows raw HTML in a previewed snippet as code"] = function()
  local html = pandoc({
    "#+begin_src markdown",
    "Press <kbd>C-c</kbd>",
    "",
    '<div class="open">',
    "#+end_src",
  })
  eq(html:find("Press <code>&lt;kbd&gt;</code>C-c<code>&lt;/kbd&gt;</code>", 1, true) ~= nil, true)
  local _, preview, code = tabs(html)
  local block = html:find('<pre class="sourceCode html">', preview, true)
  eq(block ~= nil and block < code, true)
  eq(html:find('<div class="open">', 1, true), nil)
  html = pandoc({ "#+begin_src org", "#+begin_export html", "<b>x</b>", "#+end_export", "#+end_src" })
  eq(html:find("<b>x</b>", 1, true), nil)
  -- Raw content for other output formats shows as code too, not dropped.
  html = pandoc({ "#+begin_src org", "#+begin_export latex", "\\newpage", "#+end_export", "#+end_src" })
  _, preview, code = tabs(html)
  local latex = html:find('<pre class="[^"]-%f[%w]latex">', preview)
  eq(latex ~= nil and latex < code, true)
end

T["pandoc marks links in a previewed snippet like those of the document"] = function()
  local html = pandoc({ "#+begin_src markdown", "[other](other.md)", "#+end_src" })
  eq(html:find('<a href="other.md" data-org-link="file:other.md">other</a>', 1, true) ~= nil, true)
end

T["pandoc keeps underscores in words of an org snippet"] = function()
  local html = pandoc({ "#+begin_src org", "move agenda_item_spec", "#+end_src" })
  eq(html:find("<p>move agenda_item_spec</p>", 1, true) ~= nil, true)
end

-- pandoc 3.11's org reader gives up on a bare \{ outside verbatim.
local unreadable = "a \\{x\\} b"

local function pandoc_run(lines)
  if vim.fn.executable("pandoc") == 0 then
    MiniTest.skip("pandoc not installed")
  end
  local got = run(backends.get("pandoc"), lines)
  return got[1] and (got[1]:gsub("%s+", " ")), got[2], got[3]
end

T["pandoc renders a document around a line it cannot read"] = function()
  local html, err, problems = pandoc_run({ "- Ort: x", "- Zitat: " .. unreadable, "- Problem: y" })
  eq(err, nil)
  eq(
    vim.tbl_map(function(p)
      return p.line
    end, problems),
    { 2 }
  )
  eq(html:find("<li>Ort: x</li>", 1, true) ~= nil, true)
  eq(html:find('<li><span class="org-preview-unparsed" id="org-preview-unparsed-2" tabindex="0"', 1, true) ~= nil, true)
  -- Inside a list item pandoc names no position on the line.
  eq(problems[1].column, nil)
  eq(html:find("<li>Problem: y</li>", 1, true) ~= nil, true)
end

T["pandoc defuses every line it cannot read"] = function()
  local _, _, problems = pandoc_run({ "* H", unreadable, "", "* G", "b " .. unreadable })
  eq(
    vim.tbl_map(function(p)
      return p.line
    end, problems),
    { 2, 5 }
  )
end

T["a defused line shows as text, markup and HTML included"] = function()
  local html = pandoc_run({ unreadable .. " @@html:<script>x()</script>@@ *bold*" })
  eq(html:find("<script>", 1, true), nil)
  eq(html:find("<strong>", 1, true), nil)
  eq(html:find("&#60;script&#62;", 1, true) ~= nil, true)
end

T["defusing keeps the line's place in headings and lists"] = function()
  local org = backends.get("pandoc").defuse
  local md = backends.get("pandoc", { filetype = "markdown" }).defuse
  local span = '<span class="org-preview-unparsed" id="org-preview-unparsed-7">a&#42;</span>'
  eq(org("** a*", 7), "** @@html:" .. span .. "@@")
  eq(org("  - a*", 7), "  - @@html:" .. span .. "@@")
  eq(org("1. a*", 7), "1. @@html:" .. span .. "@@")
  -- A table row stays a row, with the line in one cell.
  eq(org("  | a* |", 7), "  | @@html:" .. span .. "@@ |")
  eq(md("## a*", 7), "## " .. span)
  eq(md("> - a*", 7), "> - " .. span)
end

T["a defused line carries the reason as its tooltip"] = function()
  local org = backends.get("pandoc").defuse
  local tip = org("- a <b", 7, { line = 7, message = 'no "<"', column = 5 })
  eq(tip:find('aria-describedby="org-preview-reason-7"', 1, true) ~= nil, true)
  eq(tip:find("Line 7, column 5: pandoc cannot read this", 1, true) ~= nil, true)
  eq(tip:find('<span class="org-preview-reason-message">no &#34;&#60;&#34;</span>', 1, true) ~= nil, true)
  -- The whole source line, the column marked.
  eq(tip:find("<code>&#45; a <mark>&#60;</mark>b</code>", 1, true) ~= nil, true)
  -- Without a column the line stays unmarked.
  tip = org("a", 7, { line = 7, message = "m" })
  eq(tip:find("<code>a</code>", 1, true) ~= nil, true)
  eq(tip:find("<mark>", 1, true), nil)
end

T["pandoc's position becomes the column, its echo of the line is dropped"] = function()
  local _, _, problems = pandoc_run({ "* H", "", unreadable })
  eq(problems[1].message, "unexpected '{'; expecting block")
  eq(problems[1].column, 4)
  local html = pandoc_run({ "* H", "", unreadable })
  eq(html:find("Line 3, column 4: pandoc cannot read this", 1, true) ~= nil, true)
  eq(html:find("<code>a &#92;<mark>&#123;</mark>x&#92;&#125; b</code>", 1, true) ~= nil, true)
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
