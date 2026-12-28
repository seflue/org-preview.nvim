local eq = MiniTest.expect.equality
local tab = require("org-preview.tab")

local root

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      root = vim.fn.tempname() .. "/org-preview.nvim"
      vim.fn.mkdir(root .. "/.git", "p")
      vim.fn.mkdir(root .. "/docs", "p")
    end,
    post_case = function()
      vim.fn.delete(vim.fs.dirname(root), "rf")
    end,
  },
})

local function letters(project)
  return tab.generated(project):match(">([^<]*)</text>")
end

T["the title names file and project"] = function()
  eq(tab.of(root .. "/docs/a.org").title, "a.org · org-preview.nvim")
end

T["the letters come from the first two words, or from the only one"] = function()
  eq(letters("org-preview.nvim"), "OP")
  eq(letters("my_notes"), "MN")
  eq(letters("notes"), "NO")
  eq(letters(".dotfiles"), "DO")
  eq(letters("x"), "X")
  eq(letters("über uns"), "ÜU")
  eq(letters("<&>"), "?")
end

T["a project always gets the same colour, another one its own"] = function()
  local function colour(project)
    return tab.generated(project):match("oklch%([^)]*%)")
  end
  eq(colour("notes"), colour("notes"))
  eq(colour("notes") ~= colour("org-preview.nvim"), true)
end

T["a file in the project root replaces the generated icon"] = function()
  local file, own = root .. "/docs/a.org", '<svg xmlns="http://www.w3.org/2000/svg"/>'
  local generated = tab.of(file)
  vim.fn.writefile({ own }, root .. "/.org-preview.svg")
  local custom = tab.of(file)
  eq(custom.svg, own .. "\n")
  -- The URL names the content, so the browser loads a changed icon.
  eq(custom.icon ~= generated.icon, true)
  eq(custom.icon:match("^/icon/%x+%.svg$") ~= nil, true)
end

T["an own icon that is empty, too large or no SVG is left out"] = function()
  local file = root .. "/docs/a.org"
  local generated = tab.of(file).svg
  for _, content in ipairs({ "", "just text", "<svg>" .. ("x"):rep(300 * 1024) .. "</svg>" }) do
    vim.fn.writefile({ content }, root .. "/.org-preview.svg", "b")
    eq(tab.of(file).svg, generated)
  end
  local path = root .. "/.org-preview.svg"
  vim.fn.delete(path)
  vim.fn.mkdir(path)
  eq(tab.of(file).svg, generated)
  -- Files in /proc report a size of 0, whatever they hold.
  if vim.uv.fs_stat("/proc/self/mem") then
    vim.fn.delete(path, "d")
    for _, target in ipairs({ "/proc/self/mem", "/proc/self/pagemap" }) do
      vim.uv.fs_symlink(target, path)
      eq(tab.of(file).svg, generated)
      vim.fn.delete(path)
    end
  end
end

return T
