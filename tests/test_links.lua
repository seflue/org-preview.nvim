local eq = MiniTest.expect.equality
local links = require("org-preview.links")

local T = MiniTest.new_set()

T["parse"] = MiniTest.new_set()

T["parse"]["accepts file links with and without a search"] = function()
  eq(links.parse("file:other.org"), { kind = "file", path = "other.org" })
  eq(links.parse("file:sub/x.org::*Sec"), { kind = "file", path = "sub/x.org", search = "*Sec" })
  eq(links.parse("file:my notes.md::42"), { kind = "file", path = "my notes.md", search = "42" })
end

T["parse"]["accepts id, heading and custom-id links"] = function()
  eq(links.parse("id:abc-123"), { kind = "id", id = "abc-123" })
  eq(links.parse("*Intro stuff"), { kind = "file", search = "*Intro stuff" })
  eq(links.parse("#cid"), { kind = "file", search = "#cid" })
end

T["parse"]["refuses every other link type"] = function()
  for _, target in ipairs({
    "shell:rm -rf ~",
    'elisp:(delete-file "x")',
    "https://example.org",
    "http://example.org",
    "mailto:a@b.c",
    "help:foo",
    "other.org",
    "",
    "file:",
    "id:",
    "*",
    "#",
  }) do
    local link, err = links.parse(target)
    eq({ target, link, type(err) }, { target, nil, "string" })
  end
end

T["parse"]["refuses non-strings, control characters and overlong targets"] = function()
  eq(links.parse(nil), nil)
  eq(links.parse(42), nil)
  eq(links.parse("file:a.org\nshell:x"), nil)
  eq(links.parse("id:" .. ("x"):rep(2000)), nil)
end

T["find"] = MiniTest.new_set()

local doc = {
  "#+TITLE: Doc",
  "* Intro",
  "Some text with a <<target>> in it.",
  "* TODO [#A] Tasks :work:",
  ":PROPERTIES:",
  ":CUSTOM_ID: tasks-cid",
  ":END:",
  "** Plain /it/ sec",
  "the word Needle appears here",
}

T["find"]["jumps to a heading by title, ignoring keyword, priority and tags"] = function()
  eq(links.find(doc, "*Intro"), 2)
  eq(links.find(doc, "*Tasks"), 4)
  eq(links.find(doc, "*TODO Tasks"), 4)
  eq(links.find(doc, "*Plain /it/ sec"), 8)
end

T["find"]["jumps to the heading that owns a CUSTOM_ID"] = function()
  eq(links.find(doc, "#tasks-cid"), 4)
end

T["find"]["jumps to a line number, clamped to the file"] = function()
  eq(links.find(doc, "3"), 3)
  eq(links.find(doc, "999"), #doc)
end

T["find"]["searches a dedicated target, a heading, then plain text"] = function()
  eq(links.find(doc, "target"), 3)
  eq(links.find(doc, "Intro"), 2)
  eq(links.find(doc, "needle"), 9)
end

T["find"]["finds markdown headings in markdown files"] = function()
  local md = { "# Notes", "", "## Setup steps", "text" }
  eq(links.find(md, "*Setup steps", "markdown"), 3)
  eq(links.find(md, "*Setup steps"), nil)
end

T["find"]["leaves out headings and ids inside blocks"] = function()
  local text = {
    "* A",
    "#+begin_src org",
    "* Setup",
    ":PROPERTIES:",
    ":CUSTOM_ID: setup",
    ":END:",
    "#+end_src",
    "* Setup",
    ":PROPERTIES:",
    ":CUSTOM_ID: setup",
    ":END:",
  }
  eq(links.find(text, "*Setup"), 8)
  eq(links.find(text, "#setup"), 8)
  eq(links.find({ "```sh", "# Setup", "```", "", "Setup", "=====" }, "*Setup", "markdown"), 5)
end

T["find"]["finds a heading the page leaves out"] = function()
  eq(links.find({ "* A", "* B :noexport:", "** Inner" }, "*Inner"), 3)
end

T["find"]["reports what it cannot find"] = function()
  local line, err = links.find(doc, "*Nowhere")
  eq(line, nil)
  eq(type(err), "string")
  eq(links.find(doc, "#nope"), nil)
  eq(links.find(doc, "absent text"), nil)
end

T["resolve_path"] = MiniTest.new_set()

local root

local function tree()
  root = vim.fn.tempname()
  vim.fn.mkdir(root .. "/proj/.git", "p")
  vim.fn.mkdir(root .. "/proj/sub", "p")
  vim.fn.writefile({ "* A" }, root .. "/proj/a.org")
  vim.fn.writefile({ "* B" }, root .. "/proj/sub/b.org")
  vim.fn.writefile({ "* O" }, root .. "/outside.org")
  vim.uv.fs_symlink(root .. "/outside.org", root .. "/proj/escape.org")
  root = vim.uv.fs_realpath(root)
  return root .. "/proj/sub/b.org"
end

T["resolve_path"]["resolves relative to the linking file, inside its project"] = function()
  local from = tree()
  eq(links.resolve_path("../a.org", from), root .. "/proj/a.org")
  eq(links.resolve_path("b.org", from), root .. "/proj/sub/b.org")
  eq(links.resolve_path(root .. "/proj/a.org", from), root .. "/proj/a.org")
  vim.fn.delete(root, "rf")
end

T["resolve_path"]["refuses paths outside the project root, also through symlinks"] = function()
  local from = tree()
  for _, p in ipairs({ "../../outside.org", root .. "/outside.org", "../escape.org", "/dev/zero" }) do
    local path, err = links.resolve_path(p, from)
    eq({ p, path, type(err) }, { p, nil, "string" })
  end
  vim.fn.delete(root, "rf")
end

T["resolve_path"]["refuses binary files, so a PDF does not open as a buffer"] = function()
  local from = tree()
  local f = assert(io.open(root .. "/proj/doc.pdf", "wb"))
  f:write("%PDF-1.7\n\0\0\1stream")
  f:close()
  local path, err = links.resolve_path("../doc.pdf", from)
  eq({ path, err }, { nil, "not a text file: ../doc.pdf" })
  vim.fn.delete(root, "rf")
end

T["resolve_path"]["opens text files of any type"] = function()
  local from = tree()
  vim.fn.writefile({ "return {}" }, root .. "/proj/init.lua")
  vim.fn.writefile({}, root .. "/proj/empty.txt")
  eq(links.resolve_path("../init.lua", from), root .. "/proj/init.lua")
  eq(links.resolve_path("../empty.txt", from), root .. "/proj/empty.txt")
  vim.fn.delete(root, "rf")
end

T["resolve_path"]["refuses missing files, directories and unnamed buffers"] = function()
  local from = tree()
  eq(links.resolve_path("missing.org", from), nil)
  eq(links.resolve_path("..", from), nil)
  eq(links.resolve_path("a.org", ""), nil)
  vim.fn.delete(root, "rf")
end

return T
