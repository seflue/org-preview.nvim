local asset = require("org-preview.asset")
local backends = require("org-preview.backends")
local d2 = require("org-preview.d2")
local links = require("org-preview.links")
local orgmode = require("org-preview.orgmode")
local outline = require("org-preview.outline")
local page = require("org-preview.page")
local server = require("org-preview.server")
local sync = require("org-preview.sync")
local tab = require("org-preview.tab")

local M = {}

M.defaults = {
  host = "127.0.0.1",
  port = 0, -- 0 = pick a free port once per Neovim instance and keep it
  backend = "pandoc",
  css = {},
  debounce_ms = 300,
  open = true, -- open the browser via vim.ui.open when the server starts
  csl = nil, -- citation style file for the pandoc backend; nil = Chicago author-date
  mermaid_style = "modern", -- "modern" (Mermaid 13's look) or "classic" (the look up to Mermaid 12)
  theme = "VitePress", -- the page's look until the reader picks another one in the sidebar
  follow = true, -- the preview follows the active org or markdown buffer
  sync = true, -- cursor and scroll position are shared between Neovim and the page
  -- on_navigate(bufnr, filetype) runs before the preview follows a buffer;
  -- returning true means the hook took it over and the preview stays.
  on_navigate = nil,
}

M.opts = M.defaults

local state = {
  buf = nil,
  backend = nil,
  fragment = "", -- what the page shows: the published content, under a banner if any
  -- The last document that rendered, only ever replaced as a whole:
  -- { buf, file, tab, content, images }. The routes answer from it, since
  -- buf may already be a file that is not rendered yet or cannot be.
  published = nil,
  generation = 0,
  cancel_render = nil, -- ends the newest render, which may still run
  last_report = nil, -- the error or problems last notified, so each is notified once
  timer = nil,
  augroup = nil,
  buf_augroup = nil, -- autocmds on the previewed buffer; replaced on follow
  port = nil, -- port bound on the first start; reused so open tabs reconnect
  mermaid_style = nil, -- set by :OrgPreviewMermaidToggle; nil = opts.mermaid_style
  follow = nil, -- set by :OrgPreviewFollowToggle; nil = opts.follow
  sync = nil, -- set by :OrgPreviewSyncToggle; nil = opts.sync
  sync_timer = nil, -- throttles cursor pushes
  sync_win = nil, -- window the next throttled push reads the cursor from
  sync_sent = nil, -- last sync payload pushed, as JSON
  page_leads = nil, -- see view(): set while the page decides what it shows
  settling = 0, -- vim.uv.now() until which the window may still move for the page
  settle_timer = nil, -- fires once the window rests
  recent_win = nil, -- window that last showed the previewed buffer in use
  headings = nil, -- { buf, tick, list, hidden }: heading_lines of the previewed buffer
  reveal = nil, -- { buf, view? }: what reveal() shows once the page has that buffer
  entries = {}, -- history entry of the page -> { buf, mark }: see leave_entry
}

local function mermaid_style()
  return state.mermaid_style or M.opts.mermaid_style
end

-- Open pages re-render their diagrams in the pushed style.
local function push_mermaid_style()
  server.push(page.mermaid_styles[mermaid_style()], "mermaid")
end

local function syncing()
  if state.sync == nil then
    return M.opts.sync
  end
  return state.sync
end

-- The window the page and Neovim share: the current one if it has the
-- previewed buffer, else the one that last had it in use, else the first
-- that has it. Only windows of this tab page count; others are not visible.
local function sync_window()
  local current = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_buf(current) == state.buf then
    return current
  end
  local wins = vim.api.nvim_tabpage_list_wins(0)
  local recent = state.recent_win
  if recent and vim.tbl_contains(wins, recent) and vim.api.nvim_win_get_buf(recent) == state.buf then
    return recent
  end
  for _, win in ipairs(wins) do
    if vim.api.nvim_win_get_buf(win) == state.buf then
      return win
    end
  end
end

local function view_top(win)
  return vim.api.nvim_win_call(win, function()
    return vim.fn.line("w0")
  end)
end

-- Lines of the headings the page shows, and the set of lines it leaves out,
-- only recomputed once the buffer has changed.
local function heading_lines(buf)
  local tick = vim.api.nvim_buf_get_changedtick(buf)
  local cached = state.headings
  if not (cached and cached.buf == buf and cached.tick == tick) then
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    cached = { buf = buf, tick = tick, list = {} }
    for i, h in ipairs(outline.shown(lines, vim.bo[buf].filetype)) do
      cached.list[i] = h.line
    end
    cached.hidden = outline.hidden(lines, vim.bo[buf].filetype)
    state.headings = cached
  end
  return cached.list, cached.hidden
end

-- The side the reader acted on last leads: it decides what both show, and the
-- other one follows. The page leads after a scroll, a selection, a followed
-- link and Back or Forward. Neovim leads again as soon as its cursor line,
-- its view or the text changes. What Neovim shows then:
local function view(win)
  return {
    buf = state.buf,
    tick = vim.api.nvim_buf_get_changedtick(state.buf),
    win = win,
    line = vim.api.nvim_win_get_cursor(win)[1],
    top = view_top(win),
  }
end

-- A smooth-scroll plugin moves the window to where the page put it in steps.
-- Those are not the reader's, so the lead stays until the window rests.
local settle_ms = 500

local function lead_page(win)
  state.settling = vim.uv.now() + settle_ms
  state.page_leads = view(win)
end

-- Where the cursor is on the page: the anchor of its line, and the words
-- there, by which the page finds the line. The anchor is their fallback. In
-- the source of a d2 diagram also the board and what the line draws on it.
local function cursor_place(win)
  local cursor = vim.api.nvim_win_get_cursor(win)
  local headings, hidden = heading_lines(state.buf)
  local place = sync.line_to_anchor(headings, cursor[1], vim.api.nvim_buf_line_count(state.buf))
  if vim.bo[state.buf].filetype ~= "markdown" then
    local lines = vim.api.nvim_buf_get_lines(state.buf, 0, -1, false)
    local found, diagram = sync.cursor_words(lines, headings, cursor[1], cursor[2], hidden)
    place = vim.tbl_extend("error", place, found or {})
    if diagram and diagram.lang == "d2" and diagram.first < cursor[1] and cursor[1] < diagram.last then
      -- A cursor in the indentation stands at the first character.
      local indent = #lines[cursor[1]]:match("^%s*")
      local pos = math.max(cursor[2], indent) + 1
      for i = diagram.first + 1, cursor[1] - 1 do
        pos = pos + #lines[i] + 1
      end
      place.board, place.parts = d2.locate(table.concat(lines, "\n", diagram.first + 1, diagram.last - 1), pos)
    end
  end
  return place
end

-- A place only means something in its own document. After a switch the page
-- shows the old one until the new one is rendered.
local function page_is_current()
  return state.published ~= nil and state.published.buf == state.buf
end

local function page_is_behind()
  return state.published ~= nil and state.published.buf ~= state.buf
end

-- Tells the page where the cursor is and at which height of the window, as a
-- fraction (0 top, 1 bottom). While the page leads it only moves its marker.
-- With sync off the page is told so instead. Unless forced, a message that
-- says nothing new is not sent.
local function push_sync(force, win)
  if not (state.buf and vim.api.nvim_buf_is_valid(state.buf) and server.running()) then
    return
  end
  if not force and not page_is_current() then
    return
  end
  local payload = { on = false }
  if syncing() then
    win = win or sync_window()
    if not (win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == state.buf) then
      return
    end
    if not force and vim.uv.now() < state.settling then
      state.settling = vim.uv.now() + settle_ms
      state.settle_timer = state.settle_timer or vim.uv.new_timer()
      state.settle_timer:start(
        settle_ms + 10,
        0,
        vim.schedule_wrap(function()
          if state.buf and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == state.buf then
            state.page_leads = view(win)
            push_sync(true, win)
          end
        end)
      )
      return
    end
    local page_leads = vim.deep_equal(state.page_leads, view(win))
    if page_leads and not force then
      return
    end
    if not page_leads then
      state.page_leads = nil
    end
    payload = cursor_place(win)
    payload.on = true
    local winline = vim.api.nvim_win_call(win, vim.fn.winline)
    payload.ratio = math.max(0, math.min((winline - 0.5) / vim.api.nvim_win_get_height(win), 1))
    if page_leads then
      payload.scroll = false
    end
  end
  local json = vim.json.encode(payload)
  if force or json ~= state.sync_sent then
    state.sync_sent = json
    server.push(payload, "sync")
  end
end

-- Neovim jumped on a click in the page, see jump_for_page. The page scrolls to
-- the view it had there before, or else to where the cursor landed.
local function reveal()
  local shown = state.reveal.view
  state.reveal = nil
  local win = sync_window()
  if win then
    lead_page(win)
    server.push(shown and { view = shown } or { place = cursor_place(win) }, "reveal", { replay = false })
    push_sync(true, win)
  end
end

-- Holding a motion key moves the cursor faster than the page needs to follow.
-- The push reads the cursor when the timer fires, so none is lost.
local function schedule_sync(win)
  state.sync_win = win
  state.sync_timer = state.sync_timer or vim.uv.new_timer()
  if state.sync_timer:is_active() then
    return
  end
  state.sync_timer:start(
    30,
    0,
    vim.schedule_wrap(function()
      push_sync(false, state.sync_win)
    end)
  )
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
  if not vim.list_contains(page.themes, M.opts.theme) then
    vim.notify(
      ("org-preview: unknown theme %q, using %q"):format(tostring(M.opts.theme), M.defaults.theme),
      vim.log.levels.ERROR
    )
    M.opts.theme = M.defaults.theme
  end
  state.mermaid_style = nil
  state.follow = nil
  state.sync = nil
  if server.running() then
    push_mermaid_style()
    push_sync(true)
  end
end

local function push_tab(shown_tab)
  server.push({ title = shown_tab.title, icon = shown_tab.icon }, "tab")
end

local function buffer_tab()
  local name = vim.api.nvim_buf_get_name(state.buf)
  return name ~= "" and tab.of(name) or tab.unnamed("buffer " .. state.buf)
end

local function render()
  if not state.buf or not vim.api.nvim_buf_is_valid(state.buf) then
    return
  end
  state.generation = state.generation + 1
  local generation = state.generation
  local buf = state.buf
  local lines = vim.api.nvim_buf_get_lines(state.buf, 0, -1, false)
  local file = vim.api.nvim_buf_get_name(state.buf)
  local dir = vim.fs.dirname(file)
  local cwd = vim.fn.isdirectory(dir) == 1 and dir or nil
  local shown_tab = buffer_tab()
  -- Renders are async and may finish out of order; only the newest may
  -- publish, and none after :OrgPreviewStop.
  local function current()
    return generation == state.generation and server.running()
  end
  if state.cancel_render then
    state.cancel_render()
  end
  state.cancel_render = backends.run(state.backend, lines, function(html, err, problems)
    if not current() then
      return
    end
    local report = err
    if not err and problems then
      report = table.concat(
        vim.tbl_map(function(p)
          return ("line %d shows as plain text: %s"):format(p.line, p.message)
        end, problems),
        "\n"
      )
    end
    -- Report each distinct failure once, not on every debounce tick.
    if report ~= state.last_report then
      state.last_report = report
      if report then
        vim.notify("org-preview: " .. report, err and vim.log.levels.ERROR or vim.log.levels.WARN)
      end
    end
    if html then
      local content, images = asset.rewrite(page.fragment(html), dir)
      state.published = { buf = buf, file = file, tab = shown_tab, content = content, images = images }
    end
    -- A failed render keeps the last good content under the error.
    state.fragment = (report and page.banner(problems, err) or "")
      .. (state.published and state.published.content or "")
    server.push(state.fragment)
    if not html then
      return
    end
    push_tab(shown_tab)
    -- After the content the place is in. Not replayed: a page loaded later
    -- has not clicked anything.
    if state.reveal and state.reveal.buf == buf then
      return reveal()
    end
    -- New content shifts what the cursor's anchor points at.
    push_sync(true)
  end, cwd, current)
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
  local published = state.published
  if path == "/" then
    -- The project's own icon may have changed since the last render.
    if published and published.file ~= "" then
      published.tab = tab.of(published.file)
      push_tab(published.tab)
    end
    local shown_tab = published and published.tab or buffer_tab()
    local html = page.build({
      title = shown_tab.title,
      icon = shown_tab.icon,
      css = M.opts.css,
      fragment = state.fragment,
      mermaid_style = mermaid_style(),
      theme = M.opts.theme,
    })
    return html, nil, nil, { ["Content-Security-Policy"] = page.csp }
  end
  if path:find("^/icon/") then
    -- An own icon may come from a foreign repository, like any image.
    local shown_tab = published and published.tab or buffer_tab()
    if path ~= shown_tab.icon then
      return nil
    end
    return shown_tab.svg, "image/svg+xml", nil, asset.image_headers
  end
  local dir, name = path:match("^/(%a+)/(.+)$")
  if dir == "vendor" or dir == "style" then
    return static(dir, name)
  end
  if dir == "client" then
    -- Lua and client change together, so a plugin update must not meet a
    -- cached client.
    local body, ctype = static(dir, name)
    return body, ctype, nil, { ["Cache-Control"] = "no-cache" }
  end
  local hash, scheme, rest = path:match("^/d2/(%x+)/(%l+)/(.+)$")
  if hash and #hash == 40 and (scheme == "light" or scheme == "dark") then
    if rest == "boards.json" then
      if not published then
        return nil
      end
      local dir = vim.fs.dirname(published.file)
      return d2.boards(hash, scheme, vim.fn.isdirectory(dir) == 1 and dir or nil)
    end
    local board = rest:match("^(.+)%.svg$")
    if board then
      return d2.svg(hash, scheme, (board:gsub("%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
      end)))
    end
    return nil
  end
  local query = path:match("^/asset%?(.*)")
  -- An unnamed buffer has no directory, so no local images.
  if query and published and published.file ~= "" then
    return asset.serve(published.file, query, published.images)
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
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = state.buf_augroup,
    buffer = buf,
    desc = "org-preview: show the cursor position in the page",
    callback = function()
      state.recent_win = vim.api.nvim_get_current_win()
      if syncing() then
        schedule_sync(state.recent_win)
      end
    end,
  })
  -- zt, zb, C-e and the mouse wheel move the view without the cursor; a
  -- picker (e.g. a buffer search) scrolls the window from another one.
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = state.buf_augroup,
    desc = "org-preview: show the scrolled window's cursor height in the page",
    callback = function()
      if not syncing() then
        return
      end
      for key in pairs(vim.v.event) do
        local win = tonumber(key)
        if win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == state.buf then
          return schedule_sync(win)
        end
      end
      -- v:event is empty when the event is triggered by hand.
      schedule_sync(sync_window())
    end,
  })
  vim.api.nvim_create_autocmd({ "WinEnter", "BufWinEnter" }, {
    group = state.buf_augroup,
    buffer = buf,
    desc = "org-preview: remember the window in use",
    callback = function()
      state.recent_win = vim.api.nvim_get_current_win()
    end,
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

-- Links and selections land in the window the page and Neovim share (see
-- sync_window); without one, in the current window.
local function preview_window()
  return sync_window() or vim.api.nvim_get_current_win()
end

-- Shows buf in win, the jump from where win was in its jumplist.
local function show_buffer(win, buf)
  return pcall(vim.api.nvim_win_call, win, function()
    vim.cmd("normal! m'")
    if vim.api.nvim_win_get_buf(win) ~= buf then
      vim.api.nvim_win_set_buf(win, buf)
    end
  end)
end

-- A message wider than the command line stops Neovim at its "Press ENTER"
-- prompt, and every later click from the page waits for that key. So the
-- message is one line that fits, shown after the page has its answer.
local function refuse(status, err)
  vim.schedule(function()
    local msg = ("org-preview: " .. err):gsub("%s+", " ")
    local room = math.max(vim.v.echospace, 1)
    if vim.fn.strdisplaywidth(msg) > room then
      msg = vim.fn.strcharpart(msg, 0, room - 1)
      while vim.fn.strdisplaywidth(msg) > room - 1 do
        msg = vim.fn.strcharpart(msg, 0, vim.fn.strchars(msg) - 1)
      end
      msg = msg .. "…"
    end
    vim.notify(msg, vim.log.levels.WARN)
  end)
  return status, err
end

-- The page names each entry of its history. Neovim notes where its cursor was
-- when the reader left one, so Back leads there even where the jumplist, which
-- keeps every line only once, counts differently.
local entries_ns = vim.api.nvim_create_namespace("org-preview-entries")

local function leave_entry(entry, win)
  if type(entry) ~= "string" or #entry > 100 then
    return
  end
  local buf = vim.api.nvim_win_get_buf(win)
  local cursor = vim.api.nvim_win_get_cursor(win)
  local old = state.entries[entry]
  if old and vim.api.nvim_buf_is_valid(old.buf) then
    vim.api.nvim_buf_del_extmark(old.buf, entries_ns, old.mark)
  end
  local mark = vim.api.nvim_buf_set_extmark(buf, entries_ns, cursor[1] - 1, cursor[2], {})
  state.entries[entry] = { buf = buf, mark = mark }
end

-- Moves win to where the entry was left, unless it is there. False when that
-- place is gone, nil when the entry is unknown.
local function return_to_entry(entry, win)
  local place = state.entries[entry]
  if not place then
    return nil
  end
  local mark = vim.api.nvim_buf_is_loaded(place.buf)
      and vim.api.nvim_buf_get_extmark_by_id(place.buf, entries_ns, place.mark, {})
    or {}
  if not mark[1] then
    return false
  end
  if vim.api.nvim_win_get_buf(win) == place.buf and vim.api.nvim_win_get_cursor(win)[1] == mark[1] + 1 then
    return true
  end
  return (
    pcall(function()
      vim.api.nvim_win_set_buf(win, place.buf)
      vim.api.nvim_win_set_cursor(win, { mark[1] + 1, mark[2] })
    end)
  )
end

-- Runs `go`, which jumps in Neovim for a click in the page and tells whether
-- it could, and has the page show where that led (see reveal) as soon as it
-- has the document. `go` can also return the view to show there. The page
-- stays as it is when the preview did not follow (follow off, or on_navigate).
local function jump_for_page(go)
  local ok, shown = go()
  if not ok or vim.api.nvim_get_current_buf() ~= state.buf then
    return
  end
  state.reveal = { buf = state.buf, view = shown }
  if page_is_current() then
    reveal()
  end
end

-- Jumps to a line for a click in the page. The jump lands in the jumplist, so
-- C-o (or the browser's Back, see jump) returns. `entry`: the history entry
-- the page leaves with it.
local function jump_to(buf, line, entry)
  local win = preview_window()
  local ok, err
  jump_for_page(function()
    leave_entry(entry, win)
    ok, err = show_buffer(win, buf)
    if ok then
      vim.api.nvim_set_current_win(win)
      vim.api.nvim_win_set_cursor(win, { line, 0 })
      vim.cmd("normal! zv")
    end
    return ok
  end)
  if not ok then
    return refuse(409, tostring(err))
  end
end

-- POST /heading {index, from?}: the reader clicked the heading with this number in
-- the table of contents.
local function open_heading(msg)
  local index = msg.index
  if type(index) ~= "number" or index ~= math.floor(index) or index < 1 then
    return 400, "index: positive integer expected"
  end
  local line = page_is_current() and heading_lines(state.buf)[index]
  if not line then
    return 404, "no such heading"
  end
  return jump_to(state.buf, line, msg.from)
end

-- POST /open {target, from?}: follow an org link clicked in the page.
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
  return jump_to(buf, math.max(1, math.min(line or 1, #lines)), msg.from)
end

local function finite(n)
  return type(n) == "number" and n == n and math.abs(n) ~= math.huge
end

-- POST /jump {delta, view?, from?, to?}: the browser's Back (delta < 0) and
-- Forward over the history entries clicked links added, as C-o and C-i in
-- Neovim. `from` and `to` name the entries it leads from and to. `view` is
-- what the page showed there, { index, offset }. The page gets it back once it
-- shows that document again.
local function jump(msg)
  local delta = msg.delta
  if type(delta) ~= "number" or delta ~= math.floor(delta) or delta == 0 or math.abs(delta) > 100 then
    return 400, "delta: nonzero integer up to 100 expected"
  end
  local shown = type(msg.view) == "table" and msg.view or {}
  shown = finite(shown.index) and finite(shown.offset) and { index = shown.index, offset = shown.offset } or nil
  jump_for_page(function()
    local win = preview_window()
    vim.api.nvim_set_current_win(win)
    leave_entry(msg.from, win)
    vim.cmd.normal({ args = { math.abs(delta) .. (delta < 0 and "\15" or "\t") }, bang = true })
    return true, return_to_entry(msg.to, win) ~= false and shown or nil
  end)
end

local function parse_anchor(msg)
  if finite(msg.index) and finite(msg.fraction) then
    return { index = math.max(0, math.floor(msg.index)), fraction = msg.fraction }
  end
end

-- Calls inside nvim_win_call. A closed fold is one row, and
-- nvim_win_text_height does not know: it gives 1 for every line of the fold.
local function fold_start(line)
  local first = vim.fn.foldclosed(line)
  return first == -1 and line or first
end

-- Line `top` as first row, the last line that fits whole in the window.
local function bottom_line(win, top)
  local height = vim.api.nvim_win_get_height(win)
  local count = vim.api.nvim_buf_line_count(state.buf)
  local line, used = top, 0
  while line <= count do
    local rows = vim.api.nvim_win_text_height(win, { start_row = line - 1, end_row = line - 1 }).all
    if used + rows > height then
      break
    end
    used = used + rows
    local last = vim.fn.foldclosedend(line)
    line = (last == -1 and line or last) + 1
  end
  return math.max(top, line - 1)
end

-- POST /scroll {index, fraction, ratio, text?, heading?, gap?, drawing?}: the page's
-- viewport shows the anchor at `ratio` of its height; the window gets that
-- line at the same relative height. `text` is the words the page shows
-- there: where they are found in the section, they name the line, and the
-- row of the word within a wrapped line. `heading`: the section's heading is
-- there. `gap` (0 to 1): no text is there, but an image or space, that far
-- from the text above to the words of `text` below; the line is as far
-- between their lines. `drawing`: a drawn diagram is in the gap. The cursor stays unless it would leave the window
-- (scrolloff).
local function scroll(msg)
  local anchor = parse_anchor(msg)
  if not (anchor and finite(msg.ratio)) then
    return 400, "index, fraction, ratio: numbers expected"
  end
  -- Until a new document is rendered, the reader scrolls the old one.
  local win = syncing() and state.buf and not page_is_behind() and sync_window()
  if not win then
    return
  end
  local count = vim.api.nvim_buf_line_count(state.buf)
  local headings, hidden = heading_lines(state.buf)
  local target, col
  if msg.heading == true and headings[anchor.index] then
    target = headings[anchor.index]
  elseif type(msg.text) == "string" then
    local lines = vim.api.nvim_buf_get_lines(state.buf, 0, -1, false)
    target, col = sync.find_in_section(lines, headings, anchor, msg.text)
    if target and finite(msg.gap) then
      local above = sync.text_line_before(lines, headings, target, hidden, msg.drawing == true)
      target = math.floor(above + math.max(0, math.min(msg.gap, 1)) * (target - above) + 0.5)
      col = nil
    end
  end
  target = target or sync.anchor_to_line(headings, anchor, count)
  local height = vim.api.nvim_win_get_height(win)
  local row = math.min(math.floor(math.max(0, math.min(msg.ratio, 1)) * height), height - 1)
  -- Neovim shows the cursor first, so it has to be inside the new view.
  local scrolloff = vim.wo[win].scrolloff
  if scrolloff < 0 then
    scrolloff = vim.o.scrolloff
  end
  scrolloff = math.min(scrolloff, math.floor((height - 1) / 2))
  local before = vim.api.nvim_win_get_cursor(win)[1]
  local after = vim.api.nvim_win_call(win, function()
    -- Wrapped lines take several rows; step up until `row` rows lie above
    -- the word, counting the target's own rows before it.
    local used = 0
    if col and col > 0 and vim.fn.foldclosed(target) == -1 then
      local vcol = vim.fn.virtcol({ target, col + 1 })
      used = vim.api.nvim_win_text_height(win, { start_row = target - 1, end_row = target - 1, end_vcol = vcol }).all
        - 1
    end
    local top = fold_start(target)
    while top > 1 do
      local above = fold_start(top - 1)
      local rows = vim.api.nvim_win_text_height(win, { start_row = above - 1, end_row = above - 1 }).all
      if used + rows > row then
        -- The window starts at a line, so the word lands on `row` only
        -- roughly: take the start that puts it nearer.
        if used + rows - row < row - used then
          top = above
        end
        break
      end
      used = used + rows
      top = above
    end
    local bottom = bottom_line(win, top)
    local lowest = top == 1 and 1 or top + scrolloff
    local highest = bottom >= count and count or bottom - scrolloff
    local cursor = math.max(lowest, math.min(before, highest))
    vim.fn.winrestview({ topline = top, lnum = cursor })
    return vim.api.nvim_win_get_cursor(win)[1]
  end)
  lead_page(win)
  if after ~= before then
    push_sync(true, win)
  end
end

-- POST /select {index, fraction, text}: the reader selected `text` in the
-- page. The cursor goes to where it is in the buffer (or to the anchor's
-- line when the text is not found), in the window that shows the buffer or,
-- without one, in the current window. The page stays as it is: it already
-- shows the spot, and a push would scroll it under the reader's selection.
local function select_text(msg)
  local anchor = parse_anchor(msg)
  if not (anchor and type(msg.text) == "string") then
    return 400, "index, fraction, text: numbers and a string expected"
  end
  if not (syncing() and state.buf) or page_is_behind() then
    return
  end
  local lines = vim.api.nvim_buf_get_lines(state.buf, 0, -1, false)
  local headings = heading_lines(state.buf)
  local line, col = sync.find_in_section(lines, headings, anchor, msg.text)
  if not line then
    line, col = sync.anchor_to_line(headings, anchor, #lines), 0
  end
  local win = preview_window()
  local ok, err = show_buffer(win, state.buf)
  if not ok then
    return refuse(409, tostring(err))
  end
  vim.api.nvim_set_current_win(win)
  vim.api.nvim_win_set_cursor(win, { line, col })
  vim.cmd("normal! zv")
  lead_page(win)
end

local messages = { open = open_link, heading = open_heading, jump = jump, scroll = scroll, select = select_text }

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
  state.published = nil
  -- The page asks again once a diagram's run ends; not replayed, since a
  -- page loaded later asks on its own.
  d2.start(function(hash, scheme)
    server.push({ hash = hash, scheme = scheme }, "d2", { replay = false })
  end)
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
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = state.augroup,
    pattern = "*.d2",
    desc = "org-preview: render the diagrams that may import the saved file",
    callback = function()
      d2.revision = d2.revision + 1
      schedule_render()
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
  -- Tells a page that sync is off before the first render finishes.
  push_sync(true)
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

--- Turn sharing the cursor and scroll position with the page off or on.
--- The choice lasts until setup().
function M.toggle_sync()
  state.sync = not syncing()
  state.page_leads = nil
  if server.running() then
    push_sync(true)
  end
  vim.notify("org-preview: sync " .. (state.sync and "on" or "off"))
end

function M.stop()
  for _, name in ipairs({ "timer", "sync_timer" }) do
    if state[name] then
      state[name]:stop()
      state[name]:close()
      state[name] = nil
    end
  end
  for _, group in ipairs({ "augroup", "buf_augroup" }) do
    if state[group] then
      vim.api.nvim_del_augroup_by_id(state[group])
      state[group] = nil
    end
  end
  server.stop()
  d2.stop()
  if state.cancel_render then
    state.cancel_render()
    state.cancel_render = nil
  end
  state.buf = nil
  state.backend = nil
  state.fragment = ""
  state.published = nil
  state.last_report = nil
  state.reveal = nil
  state.entries = {}
  state.sync_sent = nil
  state.sync_win = nil
  state.page_leads = nil
  state.settling = 0
  if state.settle_timer then
    state.settle_timer:stop()
  end
  state.recent_win = nil
  state.headings = nil
end

return M
