-- A backend turns org source lines into an HTML *fragment* (no <html>/<head>).
-- Page assembly (CSS, live-reload script) happens in page.lua, so backends
-- stay symmetric and can be swapped via opts.backend.
--
-- Backend shape:
--   cmd    string[]  command reading org from stdin, writing HTML to stdout
--   render function(lines, cb)  optional; overrides cmd for non-CLI backends
--   defuse function(line, n)  optional; the line rewritten as plain text,
--          for a line cmd cannot read (see run)
local M = {}

local plugin_root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2))))

--- A line the backend cannot read, as an HTML span showing it as text.
--- Every ASCII punctuation mark becomes a numeric entity, so neither the
--- reader nor the page finds markup, HTML or an end of the snippet in it.
local function unparsed(text, line)
  return ('<span class="org-preview-unparsed" id="org-preview-unparsed-%d">%s</span>'):format(
    line,
    (text:gsub("%p", function(c)
      return ("&#%d;"):format(c:byte())
    end))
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
local function defuse_org(s, line)
  local head, text
  local indent, row = s:match("^(%s*)|(.-)|?%s*$")
  if indent then
    return indent .. "| @@html:" .. unparsed(vim.trim(row), line) .. "@@ |"
  elseif s:find("^%*+%s") then
    head = s:match("^%*+%s+")
    text = s:sub(#head + 1)
  else
    head, text = split(s, { "[-+*]%s+", "%d+[.)]%s+" })
  end
  return head .. "@@html:" .. unparsed(text, line) .. "@@"
end

--- Markdown line → raw HTML span after its heading, quote and list markers.
local function defuse_markdown(s, line)
  local head, text = split(s, { "#+%s+", ">%s*", "[-+*]%s+", "%d+[.)]%s+" })
  return head .. unparsed(text, line)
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
    -- Lines run puts before the source. Only a_{b} is a subscript, so
    -- identifiers like file_name stay as written. Org options apply from
    -- where they stand, so a ^: option in the file takes over after it.
    -- filters/org-preview.lua repeats this for org src blocks.
    prelude = { "#+OPTIONS: ^:{}" },
    -- defuse(line_text, line_number): the line rewritten so the reader
    -- takes it as plain text, keeping its heading or list marker.
    defuse = defuse_org,
  },
}

-- How many lines a render defuses before it gives up on the document.
local max_defused = 10

--- Run the backend command once. done(stdout) on success, done(nil, err,
--- stderr) on failure; stderr is nil when the command could not start.
local function exec(backend, lines, cwd, done)
  if backend.prelude then
    lines = vim.list_extend(vim.list_slice(backend.prelude), lines)
  end
  local input = table.concat(lines, "\n") .. "\n"
  -- vim.system raises on spawn failure (e.g. ENOENT); report it like any
  -- other backend error instead of unwinding into the caller.
  local ok, err = pcall(
    vim.system,
    backend.cmd,
    { stdin = input, text = true, cwd = cwd },
    vim.schedule_wrap(function(r)
      if r.code ~= 0 then
        return done(nil, ("%s exited %d: %s"):format(backend.cmd[1], r.code, r.stderr or ""), r.stderr or "")
      end
      done(r.stdout)
    end)
  )
  if not ok then
    done(nil, ("cannot run %s: %s"):format(backend.cmd[1], tostring(err)))
  end
end

--- The part of a backend's stderr that says what went wrong. Pandoc's
--- warnings are noise here, and its "Error at" position counts lines of
--- an internal chunk, not of the document.
local function reason(stderr)
  local kept = {}
  for _, l in ipairs(vim.split(stderr, "\n", { trimempty = true })) do
    if not (l:find("^%[WARNING%]") or l:find("^Error at ")) then
      kept[#kept + 1] = vim.trim(l)
    end
  end
  return #kept > 0 and table.concat(kept, "; ") or vim.trim(stderr)
end

--- Find the line a failing input breaks on: the last line of its shortest
--- failing prefix. hi_reason is the reason the whole input failed with.
--- done(line, reason), or nothing once alive() turns false.
local function locate(backend, lines, cwd, alive, hi_reason, done)
  local lo, hi = 1, #lines
  local function step()
    if lo >= hi then
      return done(hi, hi_reason)
    end
    local mid = math.floor((lo + hi) / 2)
    exec(backend, vim.list_slice(lines, 1, mid), cwd, function(html, _, stderr)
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
--- buffer numbers, with the reason; it comes with the html of the repaired
--- render, or with the error when the run gives up. alive() is checked
--- between the commands of the search; once false, cb is not called.
---@param backend table
---@param lines string[]
---@param cb fun(html: string|nil, err: string|nil, problems: { line: integer, message: string }[]|nil)
---@param cwd string|nil
---@param alive (fun(): boolean)|nil
function M.run(backend, lines, cb, cwd, alive)
  if backend.render then
    return backend.render(lines, cb)
  end
  alive = alive or function()
    return true
  end
  local problems, defused = {}, {}
  local function found()
    return #problems > 0 and problems or nil
  end
  local attempt
  local function blame(input, err, line, why)
    if defused[line] then
      -- Defusing this line did not help: the error spans more than it.
      return cb(nil, err, problems)
    end
    problems[#problems + 1] = { line = line, message = why }
    if not backend.defuse then
      return cb(nil, err, problems)
    end
    defused[line] = true
    input[line] = backend.defuse(input[line], line)
    attempt(input)
  end
  function attempt(input)
    exec(backend, input, cwd, function(html, err, stderr)
      if html then
        return cb(html, nil, found())
      end
      if not stderr or #input == 0 or #problems >= max_defused or not alive() then
        return cb(nil, err, found())
      end
      locate(backend, input, cwd, alive, reason(stderr), function(line, why)
        if line > 1 then
          return blame(input, err, line, why)
        end
        -- The search proves line 1 only when the empty document renders:
        -- a missing template or filter fails without any line.
        exec(backend, {}, cwd, function(empty)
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
    b.prelude = nil
    b.defuse = defuse_markdown
  end
  return b
end

return M
