-- A backend turns org source lines into an HTML *fragment* (no <html>/<head>).
-- Page assembly (CSS, live-reload script) happens in page.lua, so backends
-- stay symmetric and can be swapped via opts.backend.
--
-- Backend shape:
--   cmd    string[]  command reading org from stdin, writing HTML to stdout
--   render function(lines, cb)  optional; overrides cmd for non-CLI backends
--   defuse function(line, n, problem)  optional; the line rewritten as plain
--          text, for a line cmd cannot read (see run); problem as in run
--   read   string[]  optional; a command that fails on the lines cmd fails to
--          read but does less, for the search for such a line; output unused
--   env    table   optional; environment variables added for cmd
local M = {}

local d2 = require("org-preview.d2")

local plugin_root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2))))

--- Every ASCII punctuation mark as a numeric entity, so neither the reader
--- nor the page finds markup, HTML or an end of the snippet in s.
local function entities(s)
  return (s:gsub("%p", function(c)
    return ("&#%d;"):format(c:byte())
  end))
end

--- The source line with the character at column (1-based, counted in
--- characters) marked, or unmarked when column is unknown or past the end.
local function marked(source, column)
  local from = column and vim.fn.byteidx(source, column - 1) or -1
  local to = column and vim.fn.byteidx(source, column) or -1
  if from < 0 or to <= from then
    return entities(source)
  end
  return entities(source:sub(1, from))
    .. "<mark>"
    .. entities(source:sub(from + 1, to))
    .. "</mark>"
    .. entities(source:sub(to + 1))
end

--- A line the backend cannot read, as an HTML span showing text as plain
--- text. With problem it carries a tooltip: the line and column, the
--- reason, and the whole source line with that column marked.
local function unparsed(text, line, problem, source)
  local tip, attrs = "", ""
  if problem then
    local where = problem.column and ("Line %d, column %d"):format(line, problem.column) or ("Line %d"):format(line)
    attrs = (' tabindex="0" aria-describedby="org-preview-reason-%d"'):format(line)
    tip = table.concat({
      ('<span class="org-preview-reason" id="org-preview-reason-%d" role="tooltip">'):format(line),
      '<span class="org-preview-reason-where">' .. where .. ": pandoc cannot read this</span>",
      '<span class="org-preview-reason-message">' .. entities(problem.message) .. "</span>",
      "<code>" .. marked(source, problem.column) .. "</code>",
      "</span>",
    })
  end
  return ('<span class="org-preview-unparsed" id="org-preview-unparsed-%d"%s>%s%s</span>'):format(
    line,
    attrs,
    entities(text),
    tip
  )
end

--- Split off what gives a line its place in the document: indentation and
--- the markers matched in order, each repeatedly. The rest is text.
local function split(s, markers)
  local head = s:match("^%s*")
  local found = true
  while found do
    found = false
    for _, m in ipairs(markers) do
      local hit = s:match("^" .. m, #head + 1)
      if hit and hit ~= "" then
        head, found = head .. hit, true
      end
    end
  end
  return head, s:sub(#head + 1)
end

--- Org line → org line the reader takes as text. Headings only start at
--- the line start; there a * is no list bullet. A table row keeps its
--- pipes and puts the whole line in one cell, so the table stays whole.
local function defuse_org(s, line, problem)
  local head, text
  local indent, row = s:match("^(%s*)|(.-)|?%s*$")
  if indent then
    return indent .. "| @@html:" .. unparsed(vim.trim(row), line, problem, s) .. "@@ |"
  elseif s:find("^%*+%s") then
    head = s:match("^%*+%s+")
    text = s:sub(#head + 1)
  else
    head, text = split(s, { "[-+*]%s+", "%d+[.)]%s+" })
  end
  return head .. "@@html:" .. unparsed(text, line, problem, s) .. "@@"
end

--- Markdown line → raw HTML span after its heading, quote and list markers.
local function defuse_markdown(s, line, problem)
  local head, text = split(s, { "#+%s+", ">%s*", "[-+*]%s+", "%d+[.)]%s+" })
  return head .. unparsed(text, line, problem, s)
end

M.builtin = {
  pandoc = {
    -- Custom template: emits a table of contents, then the body; nothing
    -- else. The highlighting CSS comes from assets/style/highlight.css as a
    -- light/dark pair, which pandoc cannot emit in one run. Math stays TeX
    -- for KaTeX in the page; --citeproc only acts on #+bibliography:.
    cmd = {
      "pandoc",
      "-f",
      "org+smart",
      "-t",
      "html5",
      "--standalone",
      "--toc",
      "--katex",
      "--citeproc",
      "--lua-filter",
      vim.fs.joinpath(plugin_root, "filters", "org-preview.lua"),
      "--template",
      vim.fs.joinpath(plugin_root, "templates", "pandoc.html"),
    },
    -- The same reader without filter, template and HTML. JSON is the
    -- cheapest output that still reads the whole document.
    read = { "pandoc", "-f", "org+smart", "-t", "json" },
    -- Lines run puts before the source. Only a_{b} is a subscript, so
    -- identifiers like file_name stay as written. Org options apply from
    -- where they stand, so a ^: option in the file takes over after it.
    -- An archived subtree is part of a note, so the page shows it; pandoc
    -- would only keep its heading.
    -- filters/org-preview.lua repeats this for org src blocks.
    prelude = { "#+OPTIONS: ^:{} arch:t" },
    -- Where filters/org-preview.lua leaves the source of d2 blocks.
    env = { ORG_PREVIEW_D2_DIR = d2.dir },
    -- defuse(line_text, line_number, problem): the line rewritten so the
    -- reader takes it as plain text, keeping its heading or list marker.
    defuse = defuse_org,
  },
}

-- How many lines a render defuses before it gives up on the document.
local max_defused = 10

--- Run the backend command once. done(stdout) on success, done(nil, err,
--- stderr) on failure; stderr is nil when the command could not start. task
--- is the run it belongs to, { cwd, proc, cancelled }: once cancelled, done
--- is not called.
local function exec(backend, lines, task, done)
  if backend.prelude then
    lines = vim.list_extend(vim.list_slice(backend.prelude), lines)
  end
  local input = table.concat(lines, "\n") .. "\n"
  local env = vim.tbl_extend("keep", { ORG_PREVIEW_D2_REVISION = tostring(d2.revision) }, backend.env or {})
  -- vim.system raises on spawn failure (e.g. ENOENT); report it like any
  -- other backend error instead of unwinding into the caller.
  local ok, proc = pcall(
    vim.system,
    backend.cmd,
    { stdin = input, text = true, cwd = task.cwd, env = env },
    vim.schedule_wrap(function(r)
      if task.cancelled then
        return
      end
      task.proc = nil
      if r.code ~= 0 then
        return done(nil, ("%s exited %d: %s"):format(backend.cmd[1], r.code, r.stderr or ""), r.stderr or "")
      end
      done(r.stdout)
    end)
  )
  if not ok then
    return done(nil, ("cannot run %s: %s"):format(backend.cmd[1], tostring(proc)))
  end
  task.proc = proc
end

--- What a backend's stderr says went wrong: { message, at }. Pandoc's
--- warnings are noise here. Its "Error at" names a position in the input,
--- returned as at = { line, column }; for text it parses on its own, such
--- as a list item, it names an internal chunk instead, and at stays nil.
--- The source line it may echo, with a ^ under the column, is dropped:
--- the tooltip shows the line itself.
local function reason(stderr)
  local kept, at = {}, nil
  for _, l in ipairs(vim.split(stderr, "\n", { trimempty = true })) do
    local line, column = l:match("^Error at %(line (%d+), column (%d+)%)")
    if line then
      at = { tonumber(line), tonumber(column) }
    elseif l:find("^%s*%^%s*$") then
      kept[#kept] = nil
    elseif not (l:find("^%[WARNING%]") or l:find("^Error at ")) then
      kept[#kept + 1] = vim.trim(l)
    end
  end
  return { message = #kept > 0 and table.concat(kept, "; ") or vim.trim(stderr), at = at }
end

--- Find the line a failing input breaks on: the last line of its shortest
--- failing prefix. hi_reason is the reason the whole input failed with.
--- done(line, reason), or nothing once alive() turns false.
local function locate(backend, lines, task, alive, hi_reason, done)
  local lo, hi = 1, #lines
  local function step()
    if lo >= hi then
      return done(hi, hi_reason)
    end
    local mid = math.floor((lo + hi) / 2)
    exec(backend, vim.list_slice(lines, 1, mid), task, function(html, _, stderr)
      if not alive() then
        return
      end
      if html then
        lo = mid + 1
      else
        hi, hi_reason = mid, reason(stderr or "")
      end
      step()
    end)
  end
  step()
end

--- Run a backend on buffer lines. cb(html) on success, cb(nil, err) on
--- failure; cb is called on the main loop (safe for vim.api calls). cwd is
--- the directory the command runs in, so relative paths in the source
--- (e.g. #+bibliography:) resolve next to the file.
---
--- When the command fails on the document, the run looks for the line it
--- breaks on and, if the backend can defuse lines, renders again with that
--- line defused, up to 10 lines. problems lists those lines in
--- buffer numbers, with the reason and, where the backend names it, the
--- column on that line; it comes with the html of the repaired
--- render, or with the error when the run gives up. alive() is checked
--- between the commands of the search; once false, cb is not called.
---
--- Returns a function that cancels the run: it ends the command and cb is not
--- called. pandoc never finishes on some lines, so a run nobody waits for
--- must not go on. A render function cannot be cancelled.
---@param backend table
---@param lines string[]
---@param cb fun(html: string|nil, err: string|nil, problems: { line: integer, message: string, column: integer|nil }[]|nil)
---@param cwd string|nil
---@param alive (fun(): boolean)|nil
---@return fun() cancel
function M.run(backend, lines, cb, cwd, alive)
  local task = { cwd = cwd }
  local function cancel()
    task.cancelled = true
    if task.proc then
      task.proc:kill("sigterm")
      task.proc = nil
    end
  end
  if backend.render then
    backend.render(lines, cb)
    return cancel
  end
  alive = alive or function()
    return true
  end
  local problems, defused = {}, {}
  local function found()
    return #problems > 0 and problems or nil
  end
  -- With the read command when that fails on the input too. When it does
  -- not, a later step such as the filter fails, which only cmd shows.
  local function search(input, why, done)
    if not backend.read then
      return locate(backend, input, task, alive, why, done)
    end
    local reader = vim.tbl_extend("force", backend, { cmd = backend.read })
    exec(reader, input, task, function(ok)
      if alive() then
        locate(ok and backend or reader, input, task, alive, why, done)
      end
    end)
  end
  local attempt
  local function blame(input, err, line, why)
    if defused[line] then
      -- Defusing this line did not help: the error spans more than it.
      return cb(nil, err, problems)
    end
    -- The column counts only when pandoc's position is on this line; the
    -- prelude shifts its line numbers.
    local column = why.at and why.at[1] - #(backend.prelude or {}) == line and why.at[2] or nil
    local problem = { line = line, message = why.message, column = column }
    problems[#problems + 1] = problem
    if not backend.defuse then
      return cb(nil, err, problems)
    end
    defused[line] = true
    input[line] = backend.defuse(input[line], line, problem)
    attempt(input)
  end
  function attempt(input)
    exec(backend, input, task, function(html, err, stderr)
      if html then
        return cb(html, nil, found())
      end
      if not stderr or #input == 0 or #problems >= max_defused or not alive() then
        return cb(nil, err, found())
      end
      search(input, reason(stderr), function(line, why)
        if line > 1 then
          return blame(input, err, line, why)
        end
        -- The search proves line 1 only when the empty document renders:
        -- a missing template or filter fails without any line.
        exec(backend, {}, task, function(empty)
          if not alive() then
            return
          end
          if not empty then
            return cb(nil, err, found())
          end
          blame(input, err, line, why)
        end)
      end)
    end)
  end
  attempt(vim.list_slice(lines))
  return cancel
end

--- Resolve opts.backend (builtin name or backend table). Errors on an
--- unknown name or a table without cmd/render. opts.csl adds a citation
--- style to the builtin pandoc backend. opts.filetype "markdown" makes it
--- read GitHub markdown; other backends render org only and error.
---@param spec string|table
---@param opts { csl: string|nil, filetype: string|nil }|nil
function M.get(spec, opts)
  opts = opts or {}
  local b = type(spec) == "table" and spec or M.builtin[spec]
  if type(b) ~= "table" or not (b.cmd or b.render) then
    error("org-preview: unknown backend " .. vim.inspect(spec), 0)
  end
  local markdown = opts.filetype == "markdown"
  if b ~= M.builtin.pandoc then
    if markdown then
      error("org-preview: backend " .. vim.inspect(spec) .. " cannot render markdown", 0)
    end
    return b
  end
  if opts.csl or markdown then
    b = vim.deepcopy(b)
  end
  if opts.csl then
    -- Absolute, since pandoc runs in the directory of the previewed file.
    vim.list_extend(b.cmd, { "--csl", vim.fn.fnamemodify(vim.fs.normalize(opts.csl), ":p") })
  end
  if markdown then
    local from = vim.fn.index(b.cmd, "-f") + 2
    assert(from > 1, "pandoc backend without -f")
    b.cmd[from] = "gfm"
    b.read[vim.fn.index(b.read, "-f") + 2] = "gfm"
    b.prelude = nil
    b.defuse = defuse_markdown
  end
  return b
end

return M
