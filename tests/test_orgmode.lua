local eq = MiniTest.expect.equality
local orgmode = require("org-preview.orgmode")

-- Stands in for nvim-orgmode's file index (require('orgmode').files).
local function fake(files, headlines)
  local calls = {}
  package.loaded.orgmode = {
    files = {
      find_files_with_property = function(_, name, term)
        calls[#calls + 1] = { "files", name, term }
        return files[term] or {}
      end,
      find_headlines_with_property = function(_, name, term)
        calls[#calls + 1] = { "headlines", name, term }
        return headlines[term] or {}
      end,
    },
  }
  return calls
end

local function headline(filename, line)
  return {
    file = { filename = filename },
    get_range = function()
      return { start_line = line }
    end,
  }
end

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      package.loaded.orgmode = nil
    end,
  },
})

T["finds a headline by its ID property"] = function()
  local calls = fake({}, { ["abc-123"] = { headline("/notes/a.org", 7) } })
  eq({ orgmode.find_id("abc-123") }, { "/notes/a.org", 7 })
  eq(calls[#calls], { "headlines", "id", "abc-123" })
end

T["a file-level ID opens the file at its top"] = function()
  fake({ ["f-1"] = { { filename = "/notes/f.org" } } }, {})
  eq({ orgmode.find_id("f-1") }, { "/notes/f.org", 1 })
end

T["unknown and ambiguous ids are refused"] = function()
  fake({}, { dup = { headline("/a.org", 1), headline("/b.org", 2) } })
  local file, err = orgmode.find_id("missing")
  eq({ file, type(err) }, { nil, "string" })
  file, err = orgmode.find_id("dup")
  eq({ file, err:find("dup", 1, true) ~= nil }, { nil, true })
end

T["a failing lookup is refused, not raised"] = function()
  package.loaded.orgmode = setmetatable({}, {
    __index = function()
      error("orgmode not set up")
    end,
  })
  local file, err = orgmode.find_id("abc")
  eq({ file, err:find("not set up", 1, true) ~= nil }, { nil, true })
end

T["without nvim-orgmode, id links are refused with a reason"] = function()
  local file, err = orgmode.find_id("abc")
  eq(file, nil)
  eq(err:find("nvim-orgmode", 1, true) ~= nil, true)
end

return T
