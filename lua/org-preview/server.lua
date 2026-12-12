-- Minimal HTTP server on vim.uv: serves pages through an injected route
-- handler and keeps `GET /events` open as a Server-Sent Events stream.
-- Routing lives in the caller so new routes can be added without touching
-- this module.
--
-- The page talks back with `POST /<type>` and a JSON object body: one
-- message type per handler in opts.messages (e.g. open, jump). A new type
-- is one more handler; the checks below cover every type.
--
-- A request is read until its headers are complete and, for a POST, its
-- Content-Length body has arrived. Both are bounded.
local uv = vim.uv
local M = {}

local state = { srv = nil, clients = {}, last_msgs = {}, allowed_hosts = {}, allowed_origins = {} }

local max_head = 32 * 1024
local max_body = 4096

local reasons = {
  [200] = "200 OK",
  [202] = "202 Accepted",
  [400] = "400 Bad Request",
  [403] = "403 Forbidden",
  [404] = "404 Not Found",
  [409] = "409 Conflict",
  [411] = "411 Length Required",
  [413] = "413 Content Too Large",
  [415] = "415 Unsupported Media Type",
  [422] = "422 Unprocessable Content",
  [503] = "503 Service Unavailable",
}

local function respond(c, status, ctype, body, headers)
  if c:is_closing() then
    return
  end
  local extra = ""
  for name, value in pairs(headers or {}) do
    -- A line break would let a value start its own header or the body.
    extra = extra .. ("%s: %s\r\n"):format((name:gsub("[\r\n]", "")), (value:gsub("[\r\n]", "")))
  end
  c:write(
    ("HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %d\r\n%sConnection: close\r\n\r\n"):format(
      status,
      ctype,
      #body,
      extra
    ) .. body,
    function()
      c:close()
    end
  )
end

local function no_content(c)
  if c:is_closing() then
    return
  end
  c:write("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n", function()
    c:close()
  end)
end

local function prune()
  for i = #state.clients, 1, -1 do
    if state.clients[i]:is_closing() then
      table.remove(state.clients, i)
    end
  end
end

-- Header names lowercased; the first of repeated headers wins.
local function parse_headers(head)
  local headers = {}
  for line in head:gmatch("\r\n([^\r\n]+)") do
    local name, value = line:match("^([^:]+):%s*(.-)%s*$")
    if name and not headers[name:lower()] then
      headers[name:lower()] = value
    end
  end
  return headers
end

local function on_get(c, path, handler)
  -- Browsers request it on every page load; a 204 keeps the console clean.
  if path == "/favicon.ico" then
    return no_content(c)
  end
  if path == "/events" then
    c:write(
      "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
        .. "Cache-Control: no-cache\r\nConnection: keep-alive\r\n\r\n"
    )
    prune()
    state.clients[#state.clients + 1] = c
    -- Replay the latest payload of each event so a client that connects
    -- (or reconnects after a server restart) after the last push is not
    -- left empty.
    for _, msg in pairs(state.last_msgs) do
      c:write(msg)
    end
    return
  end
  -- read_start runs in a fast event context where vim.api is forbidden;
  -- hop to the main loop so handlers may touch buffers.
  vim.schedule(function()
    local ok, body, ctype, status, headers = pcall(handler, path)
    if not ok then
      vim.notify("org-preview: " .. tostring(body), vim.log.levels.ERROR)
      return respond(c, "500 Internal Server Error", "text/plain", "handler failed")
    end
    if not body then
      return respond(c, "404 Not Found", "text/plain", "not found")
    end
    -- A status outside the documented set is a handler bug, not a 200.
    respond(
      c,
      reasons[status or 200] or "500 Internal Server Error",
      ctype or "text/html; charset=utf-8",
      body,
      headers
    )
  end)
end

local function on_post(c, path, body, messages)
  vim.schedule(function()
    local handler = messages[path:match("^/(%w+)$") or ""]
    if not handler then
      return respond(c, reasons[404], "text/plain", "not found")
    end
    local ok, msg = pcall(vim.json.decode, body)
    -- An object decodes to a table with string keys; an array to a list.
    if not ok or type(msg) ~= "table" or (next(msg) ~= nil and vim.islist(msg)) then
      return respond(c, reasons[400], "text/plain", "JSON object expected")
    end
    local done, status, text = pcall(handler, msg)
    if not done then
      vim.notify("org-preview: " .. tostring(status), vim.log.levels.ERROR)
      return respond(c, "500 Internal Server Error", "text/plain", "handler failed")
    end
    if not status then
      return no_content(c)
    end
    respond(c, reasons[status] or "500 Internal Server Error", "text/plain", text or "")
  end)
end

-- Handles the request in buf once it is complete. Returns true when done
-- with it, false while more bytes are needed.
local function on_request(c, buf, opts)
  local head_end = buf:find("\r\n\r\n", 1, true)
  if (head_end or #buf) > max_head then
    respond(c, reasons[400], "text/plain", "request too large")
    return true
  end
  if not head_end then
    return false
  end
  local head = buf:sub(1, head_end - 1)
  local headers = parse_headers(head)
  -- DNS rebinding: a foreign page whose name re-resolves to 127.0.0.1 is
  -- same-origin with us but still sends its own name as Host.
  if not state.allowed_hosts[(headers.host or ""):lower()] then
    respond(c, reasons[403], "text/plain", "host not allowed")
    return true
  end
  local method, path = head:match("^(%u+) (%S+)")
  if method == "GET" then
    on_get(c, path, opts.handler)
    return true
  end
  if method ~= "POST" then
    respond(c, reasons[400], "text/plain", "GET or POST only")
    return true
  end
  -- Any page in the browser can POST to a local port (CSRF), and simple
  -- requests need no CORS preflight. The browser sets Origin on every
  -- POST and a page cannot forge it, so only our own page gets through.
  if not state.allowed_origins[(headers.origin or ""):lower()] then
    respond(c, reasons[403], "text/plain", "origin not allowed")
    return true
  end
  -- A JSON content type forces a preflight on cross-origin requests,
  -- which this server never answers.
  if not (headers["content-type"] or ""):lower():match("^application/json%f[^%w/]") then
    respond(c, reasons[415], "text/plain", "application/json expected")
    return true
  end
  local length = tonumber((headers["content-length"] or ""):match("^%d+$"))
  if not length or headers["transfer-encoding"] then
    respond(c, reasons[411], "text/plain", "Content-Length expected")
    return true
  end
  if length > max_body then
    respond(c, reasons[413], "text/plain", "body too large")
    return true
  end
  local body = buf:sub(head_end + 4)
  if #body < length then
    return false
  end
  on_post(c, path, body:sub(1, length), opts.messages or {})
  return true
end

--- Start listening. handler(path) answers a GET: the body or nil for 404,
--- plus an optional content type (default HTML), status (200, 202, 403,
--- 404, 422 or 503; default 200) and table of extra response headers (name -> value).
--- messages maps a message type to its handler: `POST /<type>` with a
--- JSON object body calls it with the decoded object. It returns nothing
--- (204) or a status and a plain-text reason.
--- port 0 lets the OS pick a free one. Returns the bound port, or nil plus
--- a message when the address cannot be bound.
---@param opts { host: string, port: integer, handler: fun(path: string): (string|nil, string|nil, integer|nil, table<string, string>|nil), messages: table<string, fun(msg: table): (integer|nil, string|nil)>|nil }
---@return integer|nil port, string|nil err
function M.start(opts)
  if state.srv then
    return state.srv:getsockname().port
  end
  local srv = uv.new_tcp()
  local ok, err = srv:bind(opts.host, opts.port)
  if ok then
    ok, err = srv:listen(16, function(lerr)
      if lerr then
        return
      end
      local c = uv.new_tcp()
      srv:accept(c)
      local buf, done = "", false
      c:read_start(function(rerr, chunk)
        if rerr or not chunk then
          if not c:is_closing() then
            c:close()
          end
          return
        end
        -- Reading goes on after the request (so a closed /events stream
        -- is noticed), but further bytes are ignored.
        if done then
          return
        end
        buf = buf .. chunk
        done = on_request(c, buf, opts)
      end)
    end)
  end
  if not ok then
    srv:close()
    return nil, ("cannot listen on %s:%d: %s"):format(opts.host, opts.port, tostring(err))
  end
  state.srv = srv
  local port = srv:getsockname().port
  local bound = opts.host:find(":", 1, true) and ("[" .. opts.host .. "]") or opts.host
  state.allowed_hosts, state.allowed_origins = {}, {}
  for _, name in ipairs({ bound, "127.0.0.1", "localhost" }) do
    local host = ("%s:%d"):format(name:lower(), port)
    state.allowed_hosts[host] = true
    state.allowed_origins["http://" .. host] = true
  end
  return port
end

--- Send one SSE message (JSON-encoded so multi-line HTML fits one data: line).
--- Without an event name it is a plain message, which the client treats as
--- page content; a named event reaches the client's listener for that name.
--- A late subscriber gets the last message of each event replayed, unless
--- it was pushed with replay = false (a one-off, like a scroll request).
---@param payload any
---@param event string|nil
---@param opts { replay: boolean|nil }|nil
function M.push(payload, event, opts)
  prune()
  local msg = (event and ("event: " .. event .. "\n") or "") .. "data: " .. vim.json.encode(payload) .. "\n\n"
  if not (opts and opts.replay == false) then
    state.last_msgs[event or "message"] = msg
  end
  for _, c in ipairs(state.clients) do
    c:write(msg)
  end
end

function M.stop()
  for _, c in ipairs(state.clients) do
    if not c:is_closing() then
      c:close()
    end
  end
  state.clients = {}
  state.last_msgs = {}
  if state.srv then
    state.srv:close()
    state.srv = nil
  end
end

function M.running()
  return state.srv ~= nil
end

return M
