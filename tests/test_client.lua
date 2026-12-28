-- The browser client's logic that needs no page, run by Node's own test
-- runner. Skipped locally without node; in CI a missing node fails.
local T = MiniTest.new_set()

T["client tests pass in node"] = function()
  if vim.fn.executable("node") == 0 and not vim.env.CI then
    MiniTest.skip("node not installed")
  end
  local files = vim.fn.glob("tests/client/*.test.mjs", true, true)
  local r = vim.system(vim.list_extend({ "node", "--test" }, files), { text = true }):wait()
  if r.code ~= 0 then
    error(r.stdout .. r.stderr)
  end
end

return T
