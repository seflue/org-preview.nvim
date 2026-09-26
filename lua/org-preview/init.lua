local asset = require("org-preview.asset")
local backends = require("org-preview.backends")
local page = require("org-preview.page")
local server = require("org-preview.server")

local M = {}

M.defaults = {
  host = "127.0.0.1",
  port = 0, -- 0 = pick a free port once per Neovim instance and keep it
  backend = "pandoc",
  css = { "https://cdn.jsdelivr.net/npm/water.css@2/out/water.css" },
  debounce_ms = 300,
  open = true, -- open the browser via vim.ui.open when the server starts
  csl = nil, -- citation style file for the pandoc backend; nil = Chicago author-date
  mermaid_style = "classic", -- "classic" (dagre, classic look) or "modern" (ELK layout, neo look)
}

M.opts = M.defaults

local state = {
  buf = nil,
  backend = nil,
  fragment = "",
  generation = 0,
  last_err = nil,
  timer = nil,
  augroup = nil,
  port = nil, -- port bound on the first start; reused so open tabs reconnect
  mermaid_style = nil, -- set by :OrgPreviewMermaidToggle; nil = opts.mermaid_style
}

local function mermaid_style()
  return state.mermaid_style or M.opts.mermaid_style
end

-- Open pages re-render their diagrams in the pushed style.
local function push_mermaid_style()
  server.push(page.mermaid_styles[mermaid_style()], "mermaid")
end

---@param opts table|nil
function M.setup(opts)
  -- vim.system, vim.uv and vim.ui.open are 0.10 APIs; fail with a message
  -- instead of a cryptic nil-call later.
  if vim.fn.has("nvim-0.10") ~= 1 then
    vim.notify("org-preview.nvim requires Neovim >= 0.10", vim.log.levels.ERROR)
    return
  end
  M.opts = vim.tbl_deep_extend("force", {}, M.defaults, opts or {})
  local ok, err = pcall(backends.get, M.opts.backend)
  if not ok then
    vim.notify(tostring(err), vim.log.levels.ERROR)
  end
  if not page.mermaid_styles[M.opts.mermaid_style] then
    vim.notify(
      ("org-preview: unknown mermaid_style %q, using %q"):format(
        tostring(M.opts.mermaid_style),
        M.defaults.mermaid_style
      ),
      vim.log.levels.ERROR
    )
    M.opts.mermaid_style = M.defaults.mermaid_style
  end
  state.mermaid_style = nil
  if server.running() then
    push_mermaid_style()
  end
end

local function title()
  local name = vim.api.nvim_buf_get_name(state.buf)
  return name ~= "" and vim.fs.basename(name) or ("buffer " .. state.buf)
end

local function render()
  if not state.buf or not vim.api.nvim_buf_is_valid(state.buf) then
    return
  end
  state.generation = state.generation + 1
  local generation = state.generation
  local lines = vim.api.nvim_buf_get_lines(state.buf, 0, -1, false)
  local dir = vim.fs.dirname(vim.api.nvim_buf_get_name(state.buf))
  local cwd = vim.fn.isdirectory(dir) == 1 and dir or nil
  backends.run(state.backend, lines, function(html, err)
    -- Renders are async and may finish out of order; only the newest may
    -- publish, and none after :OrgPreviewStop.
    if generation ~= state.generation or not server.running() then
      return
    end
    if not html then
      -- Report each distinct failure once, not on every debounce tick.
      if err ~= state.last_err then
        state.last_err = err
        vim.notify("org-preview: " .. err, vim.log.levels.ERROR)
      end
      return
    end
    state.last_err = nil
    state.fragment = asset.rewrite(page.fragment(html))
    server.push(state.fragment)
  end, cwd)
end

local function schedule_render()
  state.timer = state.timer or vim.uv.new_timer()
  state.timer:stop()
  -- The timer callback runs in a fast event context; render() needs vim.api.
  state.timer:start(M.opts.debounce_ms, 0, vim.schedule_wrap(render))
end

local assets_dir =
  vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)))), "assets")
local static_types = { js = "text/javascript", css = "text/css", woff2 = "font/woff2" }

-- Serves assets/<dir>/<name>. Every segment of name must start with a
-- letter, digit or underscore, so ".." and dotfiles are refused and nothing
-- outside that directory is reachable.
local function static(dir, name)
  local ctype = static_types[name:match("%.(%w+)$") or ""]
  if not ctype then
    return nil
  end
  for segment in vim.gsplit(name, "/", { plain = true }) do
    if not segment:match("^[%w_][%w._-]*$") then
      return nil
    end
  end
  local f = io.open(vim.fs.joinpath(assets_dir, dir, name), "rb")
  if not f then
    return nil
  end
  local body = f:read("*a")
  f:close()
  return body, ctype
end

local function handle(path)
  if path == "/" then
    return page.build({ title = title(), css = M.opts.css, fragment = state.fragment, mermaid_style = mermaid_style() })
  end
  local dir, name = path:match("^/(%a+)/(.+)$")
  if dir == "vendor" or dir == "style" then
    return static(dir, name)
  end
  local query = path:match("^/asset%?(.*)")
  if query then
    -- An unnamed buffer has no directory, so no asset root.
    local file = vim.api.nvim_buf_get_name(state.buf)
    if file ~= "" then
      return asset.serve(file, query)
    end
  end
  return nil
end

function M.url()
  return ("http://%s:%d/"):format(M.opts.host, state.port or M.opts.port)
end

local function start_server()
  local port, err = server.start({ host = M.opts.host, port = state.port or M.opts.port, handler = handle })
  -- The remembered port may have been taken by another process meanwhile;
  -- with an automatic port, pick a fresh one rather than fail.
  if not port and state.port and M.opts.port == 0 then
    port, err = server.start({ host = M.opts.host, port = 0, handler = handle })
  end
  if port then
    state.port = port
  end
  return port, err
end

--- Start previewing the current buffer.
function M.start()
  local ok, backend = pcall(backends.get, M.opts.backend, { csl = M.opts.csl })
  if not ok then
    return vim.notify(tostring(backend), vim.log.levels.ERROR)
  end
  local started = not server.running()
  local port, err = start_server()
  if not port then
    return vim.notify("org-preview: " .. err, vim.log.levels.ERROR)
  end

  state.buf = vim.api.nvim_get_current_buf()
  state.backend = backend
  state.fragment = ""
  state.augroup = vim.api.nvim_create_augroup("org-preview", { clear = true })
  -- BufReadPost covers :e!, FileChangedShellPost a reload after an outside
  -- write; neither fires TextChanged.
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "InsertLeave", "BufReadPost", "FileChangedShellPost" }, {
    group = state.augroup,
    buffer = state.buf,
    desc = "org-preview: re-render after a change",
    callback = schedule_render,
  })
  vim.api.nvim_create_autocmd("BufUnload", {
    group = state.augroup,
    buffer = state.buf,
    desc = "org-preview: stop when the previewed buffer unloads",
    callback = function(ev)
      -- :e! unloads and reloads the same buffer; only stop if it stays gone.
      vim.schedule(function()
        if state.buf == ev.buf and not vim.api.nvim_buf_is_loaded(ev.buf) then
          M.stop()
        end
      end)
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = state.augroup,
    desc = "org-preview: stop on exit",
    callback = M.stop,
  })

  -- A tab still open from before a restart reconnects and gets this
  -- replayed, in case the style was toggled while the server was down.
  push_mermaid_style()
  render()
  if started and M.opts.open then
    vim.ui.open(M.url())
  end
end

function M.toggle()
  if server.running() then
    M.stop()
  else
    M.start()
  end
end

--- Switch diagrams between the modern and the classic mermaid style. An
--- open page re-renders them in place; the choice lasts until setup().
function M.toggle_mermaid()
  state.mermaid_style = mermaid_style() == "classic" and "modern" or "classic"
  if server.running() then
    push_mermaid_style()
  end
  vim.notify("org-preview: mermaid style " .. state.mermaid_style)
end

function M.stop()
  if state.timer then
    state.timer:stop()
    state.timer:close()
    state.timer = nil
  end
  if state.augroup then
    vim.api.nvim_del_augroup_by_id(state.augroup)
    state.augroup = nil
  end
  server.stop()
  state.buf = nil
  state.backend = nil
  state.fragment = ""
  state.last_err = nil
end

return M
