-- A backend turns org source lines into an HTML *fragment* (no <html>/<head>).
-- Page assembly (CSS, live-reload script) happens in page.lua, so backends
-- stay symmetric and can be swapped via opts.backend.
--
-- Backend shape:
--   cmd    string[]  command reading org from stdin, writing HTML to stdout
--   render function(lines, cb)  optional; overrides cmd for non-CLI backends
local M = {}

local plugin_root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2))))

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
  },
}

--- Run a backend on buffer lines. cb(html) on success, cb(nil, err) on failure.
--- cb is called on the main loop (safe for vim.api calls).
--- cwd is the directory the command runs in, so relative paths in the
--- source (e.g. #+bibliography:) resolve next to the file.
---@param backend table
---@param lines string[]
---@param cb fun(html: string|nil, err: string|nil)
---@param cwd string|nil
function M.run(backend, lines, cb, cwd)
  if backend.render then
    return backend.render(lines, cb)
  end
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
        return cb(nil, ("%s exited %d: %s"):format(backend.cmd[1], r.code, r.stderr or ""))
      end
      cb(r.stdout)
    end)
  )
  if not ok then
    cb(nil, ("cannot run %s: %s"):format(backend.cmd[1], tostring(err)))
  end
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
  end
  return b
end

return M
