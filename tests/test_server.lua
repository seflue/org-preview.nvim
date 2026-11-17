local H = require("tests.helpers")
local eq = MiniTest.expect.equality
local child = H.new_child()
local PORT = H.free_port()
local URL = "http://127.0.0.1:" .. PORT

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      H.restart(child)
      child.lua(([[
        _G.server = require('org-preview.server')
        server.start({ host = '127.0.0.1', port = %d, handler = function(path)
          if path == '/' then
            -- vim.api inside a handler must work (handlers run on the main loop)
            return '<p>' .. vim.fs.basename(vim.api.nvim_buf_get_name(0)) .. '</p>'
          elseif path == '/denied' then
            return 'no', 'text/plain', 403
          elseif path == '/boom' then
            error('handler exploded')
          elseif path == '/app.js' then
            return 'x()', 'text/javascript'
          elseif path == '/locked' then
            return '<svg/>', 'image/svg+xml', 200, { ['X-Content-Type-Options'] = 'nosniff' }
          elseif path == '/split' then
            return 'x', 'text/plain', 200, { ['X-Note'] = 'a\r\nX-Injected: yes' }
          end
        end, messages = {
          open = function(msg)
            _G.opened = msg
            if msg.target == 'shell:ls' then
              return 403, 'link type not allowed'
            end
          end,
        } })
      ]]):format(PORT))
    end,
    post_case = function()
      child.lua("server.stop()")
    end,
    post_once = child.stop,
  },
})

T["GET / returns handler body, handler may use vim.api"] = function()
  child.cmd("file some.org")
  local body, code = H.get(URL .. "/")
  eq(code, 200)
  eq(body, "<p>some.org</p>")
end

T["handler sets the content type, html is the default"] = function()
  local body, code = H.get(URL .. "/app.js", { "-D", "-" })
  eq(code, 200)
  eq(body:find("Content-Type: text/javascript\n", 1, true) ~= nil, true)
  body = H.get(URL .. "/", { "-D", "-" })
  eq(body:find("Content-Type: text/html; charset=utf-8\n", 1, true) ~= nil, true)
end

T["handler may set the status"] = function()
  local body, code = H.get(URL .. "/denied")
  eq({ code, body }, { 403, "no" })
end

T["handler may add response headers"] = function()
  local head, code = H.get(URL .. "/locked", { "-D", "-", "-o", "/dev/null" })
  eq(code, 200)
  eq(head:find("X-Content-Type-Options: nosniff\n", 1, true) ~= nil, true)
  eq(head:find("Content-Type: image/svg+xml\n", 1, true) ~= nil, true)
end

T["header values cannot split the response"] = function()
  local head, code = H.get(URL .. "/split", { "-D", "-", "-o", "/dev/null" })
  eq(code, 200)
  eq(head:find("\nX-Injected:", 1, true), nil)
end

T["unknown path is 404"] = function()
  local _, code = H.get(URL .. "/nope")
  eq(code, 404)
end

T["favicon is 204 without a body"] = function()
  local body, code = H.get(URL .. "/favicon.ico")
  eq(code, 204)
  eq(body, "")
end

T["push reaches an /events subscriber"] = function()
  local out = {}
  local proc = vim.system({ "curl", "-s", "-N", "-m", "3", URL .. "/events" }, { text = true }, function(r)
    out.stdout = r.stdout
  end)
  vim.wait(300)
  child.lua([[server.push('<p>x</p>\n<p>y</p>')]])
  vim.wait(4000, function()
    return out.stdout ~= nil
  end)
  proc:wait()
  eq(out.stdout:find('data: "<p>x</p>\\n<p>y</p>"\n\n', 1, true) ~= nil, true)
end

T["late /events subscriber gets the last push replayed"] = function()
  child.lua([[server.push('<p>late</p>')]])
  local body = H.get(URL .. "/events", { "-N" })
  eq(body:find('data: "<p>late</p>"\n\n', 1, true) ~= nil, true)
end

T["push with an event name sends a named SSE event"] = function()
  child.lua([[server.push({ look = 'classic' }, 'mermaid')]])
  local body = H.get(URL .. "/events", { "-N" })
  eq(body:find('event: mermaid\ndata: {"look":"classic"}\n\n', 1, true) ~= nil, true)
end

T["late /events subscriber gets the last push of each event replayed"] = function()
  child.lua([[
    server.push('<p>old</p>')
    server.push({ look = 'neo' }, 'mermaid')
    server.push({ look = 'classic' }, 'mermaid')
    server.push('<p>new</p>')
  ]])
  local body = H.get(URL .. "/events", { "-N" })
  eq(body:find('data: "<p>new</p>"\n\n', 1, true) ~= nil, true)
  eq(body:find('event: mermaid\ndata: {"look":"classic"}\n\n', 1, true) ~= nil, true)
  eq(body:find("old", 1, true), nil)
  eq(body:find("neo", 1, true), nil)
end

T["a push without replay reaches only current subscribers"] = function()
  child.lua([[server.push({ heading = 'Intro' }, 'reveal', { replay = false })]])
  local body = H.get(URL .. "/events", { "-N" })
  eq(body:find("reveal", 1, true), nil)
end

T["handler error yields 500, socket is not left open"] = function()
  local body, code = H.get(URL .. "/boom")
  eq(code, 500)
  eq(body, "handler failed")
end

T["port in use is reported, not raised"] = function()
  local res =
    child.lua_get(([[{ server.start({ host = '127.0.0.1', port = %d, handler = function() end }) }]]):format(PORT))
  eq(res, { PORT }) -- already running in this child: idempotent, reports its port
  local other = MiniTest.new_child_neovim()
  H.restart(other)
  local ok, err = unpack(
    other.lua_get(
      ([[{ require('org-preview.server').start({ host = '127.0.0.1', port = %d, handler = function() end }) }]]):format(
        PORT
      )
    )
  )
  other.stop()
  eq(ok, vim.NIL)
  eq(err:find("EADDRINUSE", 1, true) ~= nil, true)
end

T["port 0 binds a free port and reports it"] = function()
  child.lua("server.stop()")
  local port = child.lua_get([[server.start({ host = '127.0.0.1', port = 0, handler = function() return 'auto' end })]])
  eq(type(port), "number")
  eq(port > 0, true)
  local body = H.get("http://127.0.0.1:" .. port .. "/")
  eq(body, "auto")
end

T["stop frees the port for a restart"] = function()
  child.lua("server.stop()")
  eq(child.lua_get("server.running()"), false)
  child.lua(([[server.start({ host = '127.0.0.1', port = %d, handler = function() return 'again' end })]]):format(PORT))
  local body = H.get(URL .. "/")
  eq(body, "again")
end

T["foreign Host header is rejected on every route"] = function()
  for _, path in ipairs({ "/", "/events", "/favicon.ico", "/nope" }) do
    local body, code = H.get(URL .. path, { "-H", "Host: evil.example" })
    eq({ path, code, body }, { path, 403, "host not allowed" })
  end
end

T["missing Host header is rejected"] = function()
  local _, code = H.get(URL .. "/", { "-H", "Host:" })
  eq(code, 403)
end

T["localhost Host header is accepted"] = function()
  local _, code = H.get(URL .. "/", { "-H", "Host: localhost:" .. PORT })
  eq(code, 200)
end

T["loopback Host with another port is rejected"] = function()
  local _, code = H.get(URL .. "/", { "-H", "Host: 127.0.0.1:1" })
  eq(code, 403)
end

T["POST delivers a JSON message to its handler"] = function()
  local body, code = H.post(URL .. "/open", '{"target":"file:a.org"}')
  eq({ code, body }, { 204, "" })
  eq(child.lua_get("_G.opened"), { target = "file:a.org" })
end

T["the localhost origin is accepted too"] = function()
  local _, code =
    H.post(URL .. "/open", '{"target":"x"}', "http://localhost:" .. PORT, { "-H", "Host: localhost:" .. PORT })
  eq(code, 204)
end

T["a message handler may refuse with a status"] = function()
  local body, code = H.post(URL .. "/open", '{"target":"shell:ls"}')
  eq({ code, body }, { 403, "link type not allowed" })
end

T["POST without our Origin is refused before any handler runs"] = function()
  for _, origin in ipairs({ false, "https://evil.example", "http://127.0.0.1:1", "null" }) do
    local body, code = H.post(URL .. "/open", '{"target":"file:a.org"}', origin)
    eq({ origin, code, body }, { origin, 403, "origin not allowed" })
  end
  eq(child.lua_get("_G.opened"), vim.NIL)
end

T["POST with a foreign Host is refused"] = function()
  local _, code = H.post(URL .. "/open", '{"target":"x"}', nil, { "-H", "Host: evil.example" })
  eq(code, 403)
  eq(child.lua_get("_G.opened"), vim.NIL)
end

T["POST needs a JSON content type"] = function()
  -- text/plain is what a cross-site form or fetch may send without a preflight.
  local _, code = H.get(URL .. "/open", {
    "-X",
    "POST",
    "-H",
    "Origin: " .. URL,
    "-H",
    "Content-Type: text/plain",
    "--data-binary",
    '{"target":"x"}',
  })
  eq(code, 415)
  eq(child.lua_get("_G.opened"), vim.NIL)
end

T["POST bodies are bounded"] = function()
  local _, code = H.post(URL .. "/open", '{"target":"' .. ("x"):rep(5000) .. '"}')
  eq(code, 413)
  eq(child.lua_get("_G.opened"), vim.NIL)
end

T["POST needs a Content-Length"] = function()
  local _, code = H.post(URL .. "/open", '{"target":"x"}', nil, { "-H", "Transfer-Encoding: chunked" })
  eq(code, 411)
  eq(child.lua_get("_G.opened"), vim.NIL)
end

T["oversized request heads are refused"] = function()
  local _, code = H.get(URL .. "/", { "-H", "X-Big: " .. ("x"):rep(40000) })
  eq(code, 400)
end

T["POST bodies must be a JSON object"] = function()
  for _, bad in ipairs({ "not json", '"a string"', "[1]" }) do
    local _, code = H.post(URL .. "/open", bad)
    eq({ bad, code }, { bad, 400 })
  end
  eq(child.lua_get("_G.opened"), vim.NIL)
end

T["POST to an unknown message type is 404"] = function()
  local _, code = H.post(URL .. "/scroll", "{}")
  eq(code, 404)
  _, code = H.post(URL .. "/", "{}")
  eq(code, 404)
end

T["a POST body sent after its headers is awaited"] = function()
  local body = '{"target":"late"}'
  local head = table.concat({
    "POST /open HTTP/1.1",
    "Host: 127.0.0.1:" .. PORT,
    "Origin: " .. URL,
    "Content-Type: application/json",
    "Content-Length: " .. #body,
    "",
    "",
  }, "\r\n")
  local tcp = vim.uv.new_tcp()
  local reply = ""
  tcp:connect("127.0.0.1", PORT, function()
    tcp:read_start(function(_, chunk)
      if chunk then
        reply = reply .. chunk
      end
    end)
    tcp:write(head, function()
      vim.defer_fn(function()
        tcp:write(body)
      end, 200)
    end)
  end)
  vim.wait(3000, function()
    return reply ~= ""
  end)
  tcp:close()
  eq(reply:match("^HTTP/1.1 (%d+)"), "204")
  eq(child.lua_get("_G.opened"), { target = "late" })
end

return T
