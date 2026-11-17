local H = {}

local child_args = { "-u", "scripts/minimal_init.lua", "--noplugin" }

function H.new_child()
  local child = MiniTest.new_child_neovim()
  child.restart(child_args)
  return child
end

--- A port free right now, from the OS. Each test file takes its own, so
--- test runs in parallel checkouts do not reach each other's server.
---@return integer
function H.free_port()
  local tcp = assert(vim.uv.new_tcp())
  assert(tcp:bind("127.0.0.1", 0))
  local port = tcp:getsockname().port
  tcp:close()
  return port
end

function H.restart(child)
  child.restart(child_args)
end

--- Blocking HTTP GET from the test process (not the child).
---@return string body, integer code
function H.get(url, extra)
  local cmd = { "curl", "-s", "-m", "3", "-w", "\n%{http_code}" }
  vim.list_extend(cmd, extra or {})
  cmd[#cmd + 1] = url
  local r = vim.system(cmd, { text = true }):wait()
  local body, code = (r.stdout or ""):match("^(.*)\n(%d+)$")
  return body or "", tonumber(code) or 0
end

--- Blocking HTTP POST of a JSON body from the test process. The Origin is
--- the server's own unless `origin` says otherwise (false = no Origin).
---@return string body, integer code
function H.post(url, body, origin, extra)
  local args = { "-X", "POST", "-H", "Content-Type: application/json", "--data-binary", body }
  if origin ~= false then
    vim.list_extend(args, { "-H", "Origin: " .. (origin or url:match("^(https?://[^/]+)")) })
  end
  return H.get(url, vim.list_extend(args, extra or {}))
end

return H
