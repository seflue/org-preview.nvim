-- Minimal HTTP server on vim.uv: serves pages through an injected route
-- handler and keeps `GET /events` open as a Server-Sent Events stream.
-- Routing lives in the caller so new routes (e.g. following org links to
-- other files) can be added without touching this module.
--
-- Each TCP chunk is parsed as one request. Browsers on loopback send a GET
-- in a single packet, which is the only client this server is meant for.
local uv = vim.uv
local M = {}

local state = { srv = nil, clients = {}, last_msgs = {}, allowed_hosts = {} }

local reasons = { [200] = "200 OK", [403] = "403 Forbidden", [404] = "404 Not Found" }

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

local function prune()
  for i = #state.clients, 1, -1 do
    if state.clients[i]:is_closing() then
      table.remove(state.clients, i)
    end
  end
end

local function host_header(req)
  for line in req:gmatch("\r\n([^\r\n]+)") do
    local name, value = line:match("^([^:]+):%s*(.-)%s*$")
    if name and name:lower() == "host" then
      return value:lower()
    end
  end
end

local function on_request(c, req, handler)
  -- DNS rebinding: a foreign page whose name re-resolves to 127.0.0.1 is
  -- same-origin with us but still sends its own name as Host.
  if not state.allowed_hosts[host_header(req) or ""] then
    return respond(c, "403 Forbidden", "text/plain", "host not allowed")
  end
  local path = req:match("^GET (%S+)")
  if not path then
    return respond(c, "400 Bad Request", "text/plain", "GET only")
  end
  -- Browsers request it on every page load; a 204 keeps the console clean.
  if path == "/favicon.ico" then
    if c:is_closing() then
      return
    end
    return c:write("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n", function()
      c:close()
    end)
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

--- Start listening. handler(path) returns the body or nil for 404, plus an
--- optional content type (default HTML), status (200, 403 or 404;
--- default 200) and table of extra response headers (name -> value).
--- port 0 lets the OS pick a free one. Returns the bound port, or nil plus
--- a message when the address cannot be bound.
---@param opts { host: string, port: integer, handler: fun(path: string): (string|nil, string|nil, integer|nil, table<string, string>|nil) }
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
      c:read_start(function(rerr, req)
        if rerr or not req then
          if not c:is_closing() then
            c:close()
          end
          return
        end
        on_request(c, req, opts.handler)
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
  state.allowed_hosts = {}
  for _, name in ipairs({ bound, "127.0.0.1", "localhost" }) do
    state.allowed_hosts[("%s:%d"):format(name:lower(), port)] = true
  end
  return port
end

--- Send one SSE message (JSON-encoded so multi-line HTML fits one data: line).
--- Without an event name it is a plain message, which the client treats as
--- page content; a named event reaches the client's listener for that name.
---@param payload any
---@param event string|nil
function M.push(payload, event)
  prune()
  local msg = (event and ("event: " .. event .. "\n") or "") .. "data: " .. vim.json.encode(payload) .. "\n\n"
  state.last_msgs[event or "message"] = msg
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
