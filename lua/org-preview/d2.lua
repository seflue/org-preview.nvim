-- d2 diagrams. The pandoc filter keeps the source of each d2 block in the
-- cache as <sha1>.d2; the page asks /d2/<sha1>/<scheme>/boards.json, which
-- renders every board of the diagram with the d2 CLI in one run and lists
-- them. The SVG of each listed board is served from the cache.
--
-- The cache lives as long as the preview: start() creates it, stop()
-- removes it. A finished run calls the on_done given to start(), which
-- tells the page to ask again.
local asset = require("org-preview.asset")

local M = {}

M.dir = vim.fs.joinpath(vim.fn.stdpath("cache"), "org-preview", "d2", tostring(vim.fn.getpid()))

-- How long one d2 run may take. Not an option; tests shorten it.
M.timeout_ms = 30000

-- Counts the saves of d2 files. The filter puts it into the hash of a
-- diagram with imports, so after a save such a diagram is a new one.
M.revision = 0

local max_jobs = 2

local state = {
  generation = 0, -- bumped by stop(); runs from before drop their result
  running = 0,
  queue = {}, -- jobs waiting for a slot, oldest first
  pending = {}, -- key -> true while queued or running
  missing = {}, -- key -> true when d2 could not be started for it
  on_done = nil,
}

local kinds = { layers = "layer", scenarios = "scenario", steps = "step" }

local function read(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local s = f:read("*a")
  f:close()
  return s
end

local function write(path, s)
  local f = assert(io.open(path, "wb"))
  f:write(s)
  f:close()
end

local function unquote(s)
  return s:match('^"(.*)"$') or s:match("^'(.*)'$") or s
end

-- A small reader for the parts of d2 this module needs: the keys of each
-- map in order, with their value or their nested map, and where in the
-- source they stand (from, to, and open for the brace of the map). Edges are
-- entries too, with the whole edge as key.
local parse_map

local function skip_quoted(s, i)
  local q = s:sub(i, i)
  local j = i + 1
  while j <= #s do
    local c = s:sub(j, j)
    if c == "\\" then
      j = j + 2
    elseif c == q then
      return j + 1
    elseif c == "\n" then
      return j
    else
      j = j + 1
    end
  end
  return j
end

-- Whether a quote after `before` starts a string. d2 takes it for one only
-- where a name or value starts: the inch mark in 5" disk is a character.
local function opens_string(before)
  return before:find("^%s*$") or before:find("[.>(]%s*$") or before:find("%-%-%s*$") or before:find("<%-%s*$")
end

-- Index of the first character of s from i on that is in set, skipping
-- quoted strings and substitutions.
local function scan(s, i, set)
  local start = i
  while i <= #s do
    local c = s:sub(i, i)
    local substitution = s:match("^%${[^}\n]*}()", i)
    if substitution then
      i = substitution
    elseif (c == '"' or c == "'") and opens_string(s:sub(start, i - 1)) then
      i = skip_quoted(s, i)
    elseif c:find(set) then
      return i
    else
      i = i + 1
    end
  end
  return i
end

local function parse_statement(s, i)
  local start = i
  i = scan(s, i, "[:;\n{}#]")
  local entry = { key = vim.trim(s:sub(start, i - 1)), from = start }
  if s:sub(i, i) == ":" then
    i = i + 1
    while s:sub(i, i):find("[ \t]") do
      i = i + 1
    end
    local delim = s:match("^|+`*", i)
    if delim then
      -- A block string (|md ... |) may hold braces; it ends at its
      -- mirrored delimiter.
      local close = delim:reverse()
      local e = s:find(close, i + #delim, true)
      local stop = e and e + #close or #s + 1
      entry.value = s:sub(i, stop - 1)
      i = s:find("[^ \t]", stop) or #s + 1
    else
      local stop = scan(s, i, "[;\n{}#]")
      entry.value = vim.trim(s:sub(i, stop - 1))
      i = stop
    end
  end
  if s:sub(i, i) == "{" then
    entry.open = i
    entry.map, i = parse_map(s, i + 1, true)
  end
  entry.to = i - 1
  return entry, i
end

function parse_map(s, i, nested)
  local map = {}
  while i <= #s do
    local c = s:sub(i, i)
    if c:find("[%s;]") then
      i = i + 1
    elseif s:sub(i, i + 2) == '"""' then
      local e = s:find('"""', i + 3, true)
      i = e and e + 3 or #s + 1
    elseif c == "#" then
      i = (s:find("\n", i, true) or #s) + 1
    elseif c == "}" then
      if nested then
        return map, i + 1
      end
      i = i + 1
    else
      map[#map + 1], i = parse_statement(s, i)
    end
  end
  return map, i
end

local function parse(source)
  return (parse_map(source, 1, false))
end

-- The boards a board's map declares, in source order:
-- { name, kind, children }. A board declared twice is one board.
local function declared(map)
  local list, by_name = {}, {}
  local function add(name, kind, sub)
    name = unquote(name)
    local b = by_name[name]
    if not b then
      b = { name = name, kind = kind, children = {} }
      by_name[name] = b
      list[#list + 1] = b
    end
    vim.list_extend(b.children, sub and declared(sub) or {})
  end
  for _, e in ipairs(map or {}) do
    local kw, rest = e.key:match("^(%a+)%.(.+)$")
    if kinds[e.key] and e.map then
      for _, child in ipairs(e.map) do
        if child.key ~= "" and not child.key:find("[<>]") and not child.key:find("--", 1, true) then
          add(child.key, kinds[e.key], child.map)
        end
      end
    elseif kw and kinds[kw] and not rest:find(".", 1, true) then
      add(rest, kinds[kw], e.map)
    end
  end
  return list
end

-- s cut at every place where cut(s, i) gives the length of a separator,
-- quoted strings and escaped characters left whole.
local function split(s, cut)
  local parts, start, i = {}, 1, 1
  while i <= #s do
    local n = cut(s, i)
    if n then
      parts[#parts + 1] = vim.trim(s:sub(start, i - 1))
      start, i = i + n, i + n
    elseif s:find("^[\"']", i) and opens_string(s:sub(start, i - 1)) then
      i = skip_quoted(s, i)
    elseif s:sub(i, i) == "\\" then
      i = i + 2
    else
      i = i + 1
    end
  end
  parts[#parts + 1] = vim.trim(s:sub(start))
  return parts
end

local function dot(s, i)
  return s:sub(i, i) == "." and 1 or nil
end

local function arrow(s, i)
  local a = s:match("^<%-+>?", i) or s:match("^%-+>", i) or s:match("^%-%-+", i)
  return a and #a
end

-- A name as d2 reads it, without quotes and escapes.
local function plain(name)
  local single = name:match("^'(.*)'$")
  if single then
    return (single:gsub("''", "'"))
  end
  return (unquote(name):gsub("\\(.)", "%1"))
end

-- The names that lead to what key means inside container; _ is the parent.
local function absolute(container, key)
  local path = vim.list_extend({}, container)
  for _, name in ipairs(key == "" and {} or split(key, dot)) do
    if name == "_" then
      path[#path] = nil
    else
      path[#path + 1] = plain(name)
    end
  end
  return path
end

local function entry_at(map, pos)
  for _, e in ipairs(map or {}) do
    if e.from <= pos and pos <= e.to then
      return e
    end
  end
end

-- Keys that draw nothing themselves at the top of a board, next to globs,
-- filters and spread imports.
local undrawn = {
  vars = true,
  classes = true,
  direction = true,
  shape = true,
  style = true,
  label = true,
  icon = true,
  link = true,
  tooltip = true,
  ["grid-rows"] = true,
  ["grid-columns"] = true,
  ["grid-gap"] = true,
  ["vertical-gap"] = true,
  ["horizontal-gap"] = true,
}

--- What the source draws at byte `pos` (1-based): the id of the board, as in
--- board_list, and the parts there. A part is a shape, { path }, or a
--- connection, { from, to }, each named from the top of the board down. A
--- path can end in a property of the shape ("a.style"). At the top of the
--- diagram, where nothing is drawn, the board is nil: any board will do.
---@param source string
---@param pos integer
---@return string|nil board
---@return table[] parts
function M.locate(source, pos)
  local board, path, parts = {}, {}, {}
  local map = parse(source)
  while map do
    local e = entry_at(map, pos)
    map = nil
    if e then
      local inner = e.map and pos > e.open and e.map or nil
      local kind, name = e.key:match("^(%a+)%.(.+)$")
      if #path == 0 and kinds[e.key] then
        local child = entry_at(inner, pos)
        if child then
          board[#board + 1] = unquote(child.key)
          map = child.map and pos > child.open and child.map or nil
        end
      elseif #path == 0 and kinds[kind] then
        board[#board + 1] = unquote(name)
        map = inner
      elseif not (#path == 0 and undrawn[kind or e.key]) and not e.key:find("^[*&.]") then
        -- (a -> b)[0] refers to a connection made elsewhere.
        local scope, edge = e.key:match("^(.-)%.?%((.+)%)%[")
        local container = absolute(path, scope or "")
        local ends = split(edge or e.key, arrow)
        if #ends > 1 then
          for i = 1, #ends - 1 do
            parts[i] = { from = absolute(container, ends[i]), to = absolute(container, ends[i + 1]) }
          end
        else
          path = absolute(path, e.key)
          map = inner
        end
      end
    end
  end
  if #parts == 0 and #path > 0 then
    parts = { { path = path } }
  end
  if #board == 0 then
    return #parts > 0 and "/" or nil, parts
  end
  return table.concat(board, "/"), parts
end

-- The SVG files under dir, as board paths (relative, without .svg).
local function svg_files(dir)
  local list = {}
  for name, type in vim.fs.dir(dir, { depth = 32 }) do
    if type == "file" and name:match("%.svg$") then
      list[#list + 1] = name:sub(1, -5)
    end
  end
  return list
end

-- The board names a board path leads through, and the kind its folder
-- names, if any: d2 adds a layers/, scenarios/ or steps/ folder only
-- where a board has children of several kinds.
local function chain_of(path)
  local segs = vim.split(path, "/", { plain = true })
  if segs[#segs] == "index" then
    segs[#segs] = nil
  end
  local chain, hint, folder = {}, nil, nil
  for _, seg in ipairs(segs) do
    if kinds[seg] and not folder then
      folder = kinds[seg]
    else
      chain[#chain + 1] = seg
      hint, folder = folder, nil
    end
  end
  return chain, hint
end

--- The boards d2 wrote, as { id, path, parent, kind, name }, root first,
--- each board followed by its children: those the source declares in its
--- order, then the rest by name. The id joins the names from the root down
--- ("/" for the root) and parent is an id: unlike the path they stay the
--- same when a new sibling makes d2 add a kind folder. The files decide
--- which boards exist; the source decides kind and order. A board the
--- source does not declare (one from a spread import) has its folder's
--- kind, but is never a step: its place in a sequence is unknown.
local function board_list(paths, source)
  local by_key = {}
  for _, p in ipairs(paths) do
    local chain, hint = chain_of(p)
    by_key[table.concat(chain, "/")] = { path = p, depth = #chain, hint = hint, name = chain[#chain] }
  end
  local out = {}
  local function visit(key, decl, parent, kind)
    local b = by_key[key]
    local id = key == "" and "/" or key
    out[#out + 1] = { id = id, path = b.path, parent = parent, kind = b.hint or kind, name = b.name }
    local prefix = key == "" and "" or key .. "/"
    local done = {}
    for _, d in ipairs(decl) do
      local k = prefix .. d.name
      if by_key[k] and not done[k] then
        done[k] = true
        visit(k, d.children, id, d.kind)
      end
    end
    local rest = {}
    for k, c in pairs(by_key) do
      if c.depth == b.depth + 1 and k:sub(1, #prefix) == prefix and not done[k] then
        rest[#rest + 1] = k
      end
    end
    table.sort(rest)
    for _, k in ipairs(rest) do
      local hint = by_key[k].hint
      by_key[k].hint = hint ~= "step" and hint or nil
      visit(k, {}, id, nil)
    end
  end
  if by_key[""] then
    visit("", declared(parse(source)), nil, nil)
  end
  return out
end

-- The diagram's own d2-config (vars.d2-config), key -> value.
local function d2_config(tree)
  local config = {}
  -- vars: { d2-config: { pad: 0 } } can also be vars.d2-config.pad: 0.
  local function collect(map, prefix)
    for _, e in ipairs(map) do
      local key = prefix .. e.key
      local name = key:match("^vars%.d2%-config%.(.+)$")
      if name then
        config[name] = e.value and unquote(e.value)
      elseif e.map and ("vars.d2-config."):find(key .. ".", 1, true) == 1 then
        collect(e.map, key .. ".")
      end
    end
  end
  collect(tree, "")
  return config
end

local function theme_id(v)
  return v and v:match("^%d+$") and v or nil
end

--- The d2 command for a source and scheme. What the d2-config sets wins;
--- otherwise TALA with a fixed seed, a margin of 24 px instead of d2's 100,
--- and theme 0 (light) or 200 (dark).
--- --scale=1 gives the SVG its natural size, so the page shrinks a wide
--- diagram but does not blow up a small one.
--- --dark-theme repeats the theme: with a dark-theme-id in the d2-config,
--- d2 writes a prefers-color-scheme rule into the SVG, which would follow
--- the OS instead of the page; with both the same it changes nothing.
--- --bundle=false: icon URLs stay URLs for the browser, so d2 never goes
--- to the network; local images are still embedded.
local function command(source, scheme)
  local config = d2_config(parse(source))
  local cmd = { "d2", "--bundle=false", "--scale=1" }
  if not config.pad then
    table.insert(cmd, "--pad=24")
  end
  if not config["layout-engine"] then
    vim.list_extend(cmd, { "--layout=tala", "--tala-seeds=1" })
  end
  local light = theme_id(config["theme-id"]) or "0"
  local theme = scheme == "dark" and (theme_id(config["dark-theme-id"]) or theme_id(config["theme-id"]) or "200")
    or light
  vim.list_extend(cmd, { "--theme=" .. theme, "--dark-theme=" .. theme })
  return cmd
end

local function source_path(hash)
  return vim.fs.joinpath(M.dir, hash .. ".d2")
end

local function result_dir(key)
  return vim.fs.joinpath(M.dir, key)
end

local function err_path(key)
  return vim.fs.joinpath(M.dir, key .. ".err")
end

-- Moves what d2 wrote into tmp to the result directory, with boards.json.
local function store(tmp, key, source)
  local out = vim.fs.joinpath(tmp, "board")
  if vim.uv.fs_stat(out .. ".svg") then
    vim.fn.mkdir(out, "p")
    assert(os.rename(out .. ".svg", vim.fs.joinpath(out, "index.svg")))
  end
  local list = board_list(svg_files(out), source)
  write(vim.fs.joinpath(out, "boards.json"), vim.json.encode(list))
  vim.fn.delete(result_dir(key), "rf")
  assert(os.rename(out, result_dir(key)))
end

local pump

local function run(job)
  local generation = state.generation
  local source = read(source_path(job.hash))
  if not source then
    state.pending[job.key] = nil
    return
  end
  local tmp = vim.fs.joinpath(M.dir, "tmp-" .. job.key)
  vim.fn.delete(tmp, "rf")
  vim.fn.mkdir(tmp, "p")
  local cmd = command(source, job.scheme)
  vim.list_extend(cmd, { "-", vim.fs.joinpath(tmp, "board.svg") })
  state.running = state.running + 1
  -- vim.system raises when d2 cannot be started (ENOENT).
  local ok = pcall(
    vim.system,
    cmd,
    { stdin = source, text = true, cwd = job.cwd, timeout = M.timeout_ms },
    vim.schedule_wrap(function(r)
      state.running = state.running - 1
      if generation ~= state.generation then
        vim.fn.delete(tmp, "rf")
        return pump()
      end
      state.pending[job.key] = nil
      -- Success only by exit status: d2 can leave partial output behind.
      if r.code == 0 then
        local stored, err = pcall(store, tmp, job.key, source)
        if stored then
          vim.fn.delete(err_path(job.key))
        else
          write(err_path(job.key), "org-preview: cannot store the d2 output: " .. tostring(err))
        end
      elseif r.code == 124 and r.signal ~= 0 then
        write(err_path(job.key), ("d2 timed out after %g s"):format(M.timeout_ms / 1000))
      else
        write(err_path(job.key), vim.trim(r.stderr or "") ~= "" and vim.trim(r.stderr) or ("d2 exited " .. r.code))
      end
      vim.fn.delete(tmp, "rf")
      if state.on_done then
        state.on_done(job.hash, job.scheme)
      end
      pump()
    end)
  )
  if not ok then
    state.running = state.running - 1
    state.pending[job.key] = nil
    state.missing[job.key] = true
    vim.fn.delete(tmp, "rf")
    vim.schedule(function()
      if generation == state.generation and state.on_done then
        state.on_done(job.hash, job.scheme)
      end
    end)
  end
end

function pump()
  while state.running < max_jobs and #state.queue > 0 do
    run(table.remove(state.queue, 1))
  end
end

-- Whether d2 could not be started for key; asking clears it, so the next
-- request tries again.
local function take_missing(key)
  local missing = state.missing[key]
  state.missing[key] = nil
  return missing
end

--- Answer GET /d2/<hash>/<scheme>/boards.json, in the form server.lua
--- handlers return: nil (404) for a diagram no page of this preview had;
--- the board list (200), d2's error (422) or "d2 not installed" (503); or
--- 202 while it renders, after queueing a run if none is on its way.
--- cwd: where d2 runs, so imports and images resolve next to the file.
---@param hash string
---@param scheme "light"|"dark"
---@param cwd string|nil
function M.boards(hash, scheme, cwd)
  if not vim.uv.fs_stat(source_path(hash)) then
    return nil
  end
  local key = hash .. "-" .. scheme
  local list = read(vim.fs.joinpath(result_dir(key), "boards.json"))
  if list then
    return list, "application/json", 200
  end
  local err = read(err_path(key))
  if err then
    return err, "text/plain; charset=utf-8", 422
  end
  if take_missing(key) then
    return "d2 not installed", "text/plain; charset=utf-8", 503
  end
  if not state.pending[key] then
    state.pending[key] = true
    state.queue[#state.queue + 1] = { hash = hash, scheme = scheme, key = key, cwd = cwd }
    -- A run that cannot start reports it right away.
    pump()
    if take_missing(key) then
      return "d2 not installed", "text/plain; charset=utf-8", 503
    end
  end
  return "rendering", "text/plain; charset=utf-8", 202
end

--- Answer GET /d2/<hash>/<scheme>/<board>.svg: the board's SVG when
--- boards.json lists board, else nil (404). The path is never built from
--- the request: only a listed board is read.
---@param hash string
---@param scheme "light"|"dark"
---@param board string decoded board path
function M.svg(hash, scheme, board)
  local dir = result_dir(hash .. "-" .. scheme)
  local list = read(vim.fs.joinpath(dir, "boards.json"))
  for _, b in ipairs(list and vim.json.decode(list) or {}) do
    if b.path == board then
      local body = read(vim.fs.joinpath(dir, b.path .. ".svg"))
      -- An SVG opened as a page runs its scripts; see asset.lua.
      return body, body and "image/svg+xml" or nil, nil, asset.image_headers
    end
  end
  return nil
end

--- Create the cache. on_done(hash, scheme) runs when a d2 run ends.
---@param on_done fun(hash: string, scheme: string)
function M.start(on_done)
  state.on_done = on_done
  vim.fn.mkdir(M.dir, "p")
end

--- Drop queued runs and the cache. Runs still going end without effect.
function M.stop()
  state.generation = state.generation + 1
  state.queue, state.pending, state.missing = {}, {}, {}
  state.on_done = nil
  vim.fn.delete(M.dir, "rf")
end

return M
