local asset = require("org-preview.asset")
local backends = require("org-preview.backends")
local links = require("org-preview.links")
local orgmode = require("org-preview.orgmode")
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
  follow = true, -- the preview follows the active org or markdown buffer
  -- on_navigate(bufnr, filetype) runs before the preview follows a buffer;
  -- returning true means the hook took it over and the preview stays.
  on_navigate = nil,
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
  buf_augroup = nil, -- autocmds on the previewed buffer; replaced on follow
  port = nil, -- port bound on the first start; reused so open tabs reconnect
  mermaid_style = nil, -- set by :OrgPreviewMermaidToggle; nil = opts.mermaid_style
  follow = nil, -- set by :OrgPreviewFollowToggle; nil = opts.follow
  reveal = nil, -- { buf, heading? }: scrolled to once that buffer is rendered next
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
  state.follow = nil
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
  local buf = state.buf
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
    -- After the content, so the page finds the heading in it. Not
    -- replayed: a page loaded later starts at the top.
    if state.reveal and state.reveal.buf == buf then
      server.push({ heading = state.reveal.heading or vim.NIL }, "reveal", { replay = false })
      state.reveal = nil
    end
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

local function following()
  if state.follow == nil then
    return M.opts.follow
  end
  return state.follow
end

-- Point the preview at buf, rendered by backend.
local function preview(buf, backend)
  state.buf = buf
  state.backend = backend
  state.buf_augroup = vim.api.nvim_create_augroup("org-preview-buffer", { clear = true })
  -- BufReadPost covers :e!, FileChangedShellPost a reload after an outside
  -- write; neither fires TextChanged.
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "InsertLeave", "BufReadPost", "FileChangedShellPost" }, {
    group = state.buf_augroup,
    buffer = buf,
    desc = "org-preview: re-render after a change",
    callback = schedule_render,
  })
  vim.api.nvim_create_autocmd("BufUnload", {
    group = state.buf_augroup,
    buffer = buf,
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
  render()
end

local followed = { org = true, markdown = true }

-- Follow buf if it is an org or markdown file buffer and no on_navigate
-- hook takes it over.
local function follow(buf)
  if buf == state.buf or vim.bo[buf].buftype ~= "" then
    return
  end
  local ft = vim.bo[buf].filetype
  if not followed[ft] then
    return
  end
  if M.opts.on_navigate then
    local ok, taken = pcall(M.opts.on_navigate, buf, ft)
    if not ok then
      vim.notify("org-preview: on_navigate: " .. tostring(taken), vim.log.levels.ERROR)
    elseif taken == true then
      return
    end
  end
  -- A custom backend renders org only; markdown buffers are then not
  -- followed (see Backends in the docs), without a message on every visit.
  local ok, backend = pcall(backends.get, M.opts.backend, { csl = M.opts.csl, filetype = ft })
  if ok then
    preview(buf, backend)
  end
end

-- Links are followed in the window that shows the previewed buffer, where
-- the reader clicked it; without one, in the current window.
local function preview_window()
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(win) == state.buf then
      return win
    end
  end
  return vim.api.nvim_get_current_win()
end

local function refuse(status, err)
  vim.notify("org-preview: " .. err, vim.log.levels.WARN)
  return status, err
end

-- POST /open {target}: follow an org link clicked in the page. The jump
-- lands in the jumplist, so C-o (or the browser's Back, see jump) returns.
local function open_link(msg)
  local link, err = links.parse(msg.target)
  if not link then
    return refuse(403, err)
  end
  local file, line
  if link.kind == "id" then
    file, line = orgmode.find_id(link.id)
    if not file then
      return refuse(404, line)
    end
  elseif link.path then
    file, err = links.resolve_path(link.path, vim.api.nvim_buf_get_name(state.buf))
    if not file then
      return refuse(404, err)
    end
  end
  local buf = file and vim.fn.bufadd(file) or state.buf
  vim.fn.bufload(buf)
  local ft = vim.bo[buf].filetype
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  if link.search then
    line, err = links.find(lines, link.search, ft)
    if not line then
      return refuse(404, err)
    end
  end
  line = math.max(1, math.min(line or 1, #lines))
  -- The page scrolls to the heading the target lies under, or to the top.
  local heading
  for i = line, 1, -1 do
    heading = links.heading_title(lines[i], ft)
    if heading then
      break
    end
  end
  -- Set before the switch: following the new buffer renders it right away.
  state.reveal = { buf = buf, heading = heading }
  local same = buf == state.buf
  local win = preview_window()
  local ok, set_err = pcall(vim.api.nvim_win_call, win, function()
    vim.cmd("normal! m'")
    vim.api.nvim_win_set_buf(win, buf)
  end)
  if not ok then
    state.reveal = nil
    return refuse(409, tostring(set_err))
  end
  vim.api.nvim_set_current_win(win)
  vim.api.nvim_win_set_cursor(win, { line, 0 })
  vim.cmd("normal! zv")
  if same then
    -- No new content; render anyway so the page gets the reveal.
    render()
  elseif state.buf ~= buf then
    -- Not followed (follow off, or on_navigate took it).
    state.reveal = nil
  end
end

-- POST /jump {delta}: the browser's Back (delta < 0) and Forward over the
-- history entries clicked links added, as C-o and C-i in Neovim.
local function jump(msg)
  local delta = msg.delta
  if type(delta) ~= "number" or delta ~= math.floor(delta) or delta == 0 or math.abs(delta) > 100 then
    return 400, "delta: nonzero integer up to 100 expected"
  end
  vim.api.nvim_set_current_win(preview_window())
  vim.cmd.normal({ args = { math.abs(delta) .. (delta < 0 and "\15" or "\t") }, bang = true })
end

local messages = { open = open_link, jump = jump }

local function start_server()
  local opts = { host = M.opts.host, port = state.port or M.opts.port, handler = handle, messages = messages }
  local port, err = server.start(opts)
  -- The remembered port may have been taken by another process meanwhile;
  -- with an automatic port, pick a fresh one rather than fail.
  if not port and state.port and M.opts.port == 0 then
    opts.port = 0
    port, err = server.start(opts)
  end
  if port then
    state.port = port
  end
  return port, err
end

--- Start previewing the current buffer.
function M.start()
  local buf = vim.api.nvim_get_current_buf()
  local ok, backend = pcall(backends.get, M.opts.backend, { csl = M.opts.csl, filetype = vim.bo[buf].filetype })
  if not ok then
    return vim.notify(tostring(backend), vim.log.levels.ERROR)
  end
  local started = not server.running()
  local port, err = start_server()
  if not port then
    return vim.notify("org-preview: " .. err, vim.log.levels.ERROR)
  end

  state.fragment = ""
  state.augroup = vim.api.nvim_create_augroup("org-preview", { clear = true })
  vim.api.nvim_create_autocmd("BufEnter", {
    group = state.augroup,
    desc = "org-preview: follow the active buffer",
    callback = function(ev)
      if following() then
        follow(ev.buf)
      end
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
  preview(buf, backend)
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

--- Turn following the active buffer off or on. Turned on, the preview
--- shows the current buffer right away; the choice lasts until setup().
function M.toggle_follow()
  state.follow = not following()
  if state.follow and server.running() then
    follow(vim.api.nvim_get_current_buf())
  end
  vim.notify("org-preview: follow " .. (state.follow and "on" or "off"))
end

function M.stop()
  if state.timer then
    state.timer:stop()
    state.timer:close()
    state.timer = nil
  end
  for _, group in ipairs({ "augroup", "buf_augroup" }) do
    if state[group] then
      vim.api.nvim_del_augroup_by_id(state[group])
      state[group] = nil
    end
  end
  server.stop()
  state.buf = nil
  state.backend = nil
  state.fragment = ""
  state.last_err = nil
  state.reveal = nil
end

return M
