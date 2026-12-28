local eq = MiniTest.expect.equality
local backends = require("org-preview.backends")
local outline = require("org-preview.outline")

local T = MiniTest.new_set()

local function lines(text)
  return vim.split(text, "\n", { plain = true })
end

local function numbers(list)
  return vim.tbl_map(function(h)
    return h.line
  end, list)
end

local function shown(...)
  return numbers(outline.shown(...))
end

local function org_headings(text)
  return shown(lines(text), "org")
end

T["shown"] = MiniTest.new_set()

T["shown"]["lists every org heading"] = function()
  eq(org_headings("intro\n* A\ntext\n** B\n*** C\n* D"), { 2, 4, 5, 6 })
  eq(org_headings("just text"), {})
end

T["shown"]["skips a COMMENT subtree with its children"] = function()
  eq(org_headings("* A\n* COMMENT B\n** B1\n*** B2\n* C"), { 1, 5 })
  eq(org_headings("* A\n** COMMENT B\ntext\n** C\n* D"), { 1, 4, 5 })
end

T["shown"]["reads COMMENT as pandoc does"] = function()
  -- Verified with pandoc 3.10: a TODO keyword may precede COMMENT, a priority may not.
  eq(org_headings("* TODO COMMENT a\n* DONE COMMENT b\n* COMMENT\n* x"), { 4 })
  eq(org_headings("* [#A] COMMENT a\n* COMMENTED\n* comment lower\n* COMMENT:x"), { 1, 2, 3, 4 })
  eq(org_headings("* NEXT COMMENT a"), { 1 })
end

T["shown"]["knows custom TODO keywords"] = function()
  eq(org_headings("#+TODO: NEXT(n) | FIN(f)\n* NEXT COMMENT a\n* FIN COMMENT b\n* c"), { 4 })
end

T["shown"]["skips noexport subtrees"] = function()
  eq(org_headings("* A\n* B :noexport:\n** B1\n* C :x:noexport:y:\n* D"), { 1, 5 })
  eq(org_headings("* A :noexport:  \n* B\t:noexport:\n* C"), { 3 })
end

T["shown"]["keeps an archived subtree, or as much as arch: says"] = function()
  eq(org_headings("* A :ARCHIVE:\n** B\n* C :work:"), { 1, 2, 3 })
  eq(org_headings("#+OPTIONS: arch:headline\n* A :ARCHIVE:\n** B\n* C"), { 2, 4 })
  eq(org_headings("#+OPTIONS: arch:nil\n* A :ARCHIVE:\n** B\n* C"), { 4 })
  eq(org_headings("#+OPTIONS: arch:t\n* A :ARCHIVE:\n** B\n* C"), { 2, 3, 4 })
end

T["shown"]["matches tags case-sensitively and only at the end"] = function()
  eq(org_headings("* A :NoExport:\n* B :noexport:x\n* C :noexport: x"), { 1, 2, 3 })
end

T["shown"]["lets EXCLUDE_TAGS replace the default"] = function()
  eq(org_headings("#+EXCLUDE_TAGS: skip\n* A :noexport:\n* B :skip:\n* C"), { 2, 4 })
  eq(org_headings("#+exclude_tags: x y\n* A :x:\n* B :y:\n* C :noexport:"), { 4 })
end

T["shown"]["reads EXCLUDE_TAGS from anywhere in the file"] = function()
  eq(org_headings("* A :noexport:\n#+EXCLUDE_TAGS: skip\n* B :skip:"), { 1 })
end

T["shown"]["accumulates several EXCLUDE_TAGS lines"] = function()
  eq(org_headings("#+EXCLUDE_TAGS: a\n#+EXCLUDE_TAGS: b\n* A :a:\n* B :b:\n* C"), { 5 })
end

T["shown"]["lets an empty EXCLUDE_TAGS exclude nothing"] = function()
  eq(org_headings("#+EXCLUDE_TAGS:\n* A :noexport:\n* B"), { 2, 3 })
end

T["shown"]["ignores stars inside blocks"] = function()
  eq(org_headings("* A\n#+begin_src org\n* fake\n#+end_src\n* B"), { 1, 5 })
  eq(org_headings("* A\n#+BEGIN_EXAMPLE\n* fake\n#+END_EXAMPLE\n#+begin_quote\n* q\n#+end_quote\n* B"), { 1, 8 })
  -- An end line of another block type does not close the block.
  eq(org_headings("* A\n#+begin_src\n* f\n#+end_example\n* g\n#+end_src\n* B"), { 1, 7 })
end

T["shown"]["ignores a block that is never closed"] = function()
  -- Pandoc reads an open #+begin_x without its #+end_x as text, as in the middle of typing.
  eq(org_headings("* A\n#+begin_src\n* B\n#+end_example\n* C"), { 1, 3, 5 })
  eq(org_headings("* A\n#+begin_quote\n* B"), { 1, 3 })
end

T["shown"]["ignores stars inside dynamic blocks"] = function()
  eq(org_headings("* A\n#+begin: clocktable\n* fake\n#+end:\n* B"), { 1, 5 })
  eq(org_headings("* A\n#+begin: x\n* B"), { 1, 3 })
end

T["shown"]["leaves out headings deeper than six stars"] = function()
  eq(org_headings("#+OPTIONS: H:6\n* A\n****** F\n******* G\n* B"), { 2, 3, 5 })
  -- They still end and drop subtrees.
  eq(org_headings("#+OPTIONS: H:6\n****** A :noexport:\n******* B\n****** C"), { 4 })
  eq(org_headings("* A :noexport:\n******* B\n* C"), { 3 })
end

T["shown"]["stops at the OPTIONS H level"] = function()
  eq(org_headings("#+OPTIONS: H:2\n* A\n** B\n*** C\n* D"), { 2, 3, 5 })
  eq(org_headings("#+OPTIONS: toc:nil H:1 num:t\n* A\n** B"), { 2 })
  eq(org_headings("#+OPTIONS: H:9\n****** A\n******* B"), { 2 })
  eq(org_headings("* A\n** B\n#+OPTIONS: H:1"), { 1 })
end

T["shown"]["ignores directives inside blocks"] = function()
  eq(org_headings("#+begin_src org\n#+EXCLUDE_TAGS: skip\n#+end_src\n* A :noexport:\n* B"), { 5 })
end

T["shown"]["ignores indented stars and stars without a space"] = function()
  eq(org_headings("* A\n  * item\n*B\n* B"), { 1, 4 })
end

T["shown"]["lists markdown ATX headings"] = function()
  eq(shown(lines("intro\n# A\ntext\n## B\n###### C\n####### no\n#tag\n# D #"), "markdown"), { 2, 4, 5, 8 })
end

T["shown"]["lists indented and setext markdown headings"] = function()
  eq(shown(lines("   # A\n    # code\n# B"), "markdown"), { 1, 3 })
  eq(shown(lines("Title\n=====\ntext\n\nSub\n---\ntext"), "markdown"), { 1, 5 })
  eq(shown(lines("Two\nline title\n---"), "markdown"), { 1 })
  eq(shown(lines("Sub\n -  \nx"), "markdown"), { 1 })
end

T["shown"]["does not read a rule or a list item as setext"] = function()
  eq(shown(lines("text\n\n---\nmore\n\n- item\n---"), "markdown"), {})
  eq(shown(lines("> quote\n---\n```\ncode\n```\n---"), "markdown"), {})
  eq(shown(lines("# A\n---"), "markdown"), { 1 })
end

T["shown"]["skips markdown fenced code"] = function()
  local md = "# A\n```sh\n# comment\n```\n~~~\n# also\n~~~\n# B\n````\n```\n# in\n````\n# C"
  eq(shown(lines(md), "markdown"), { 1, 8, 13 })
end

T["shown"]["does not apply the org drop rule to markdown"] = function()
  eq(shown(lines("# A :noexport:\n# COMMENT b"), "markdown"), { 1, 2 })
end

T["all"] = MiniTest.new_set()

T["all"]["holds the headings the page leaves out, not those in blocks"] = function()
  local text = "* A\n* B :noexport:\n** B1\n#+begin_src org\n* fake\n#+end_src\n* COMMENT C"
  eq(numbers(outline.all(lines(text), "org")), { 1, 2, 3, 7 })
end

T["all"]["gives titles without markers, priority cookie and tags"] = function()
  local function titles(text, filetype)
    return vim.tbl_map(function(h)
      return h.title
    end, outline.all(lines(text), filetype))
  end
  eq(titles("* TODO [#A] Tasks :work:\n** Plain /it/ sec", "org"), { "TODO Tasks", "Plain /it/ sec" })
  eq(titles("## Setup\n# C#\n## Closed ##\n#", "markdown"), { "Setup", "C#", "Closed", "" })
  eq(titles("Two\nline title\n---", "markdown"), { "Two line title" })
end

T["index_at counts the headings down to a line"] = function()
  local list = outline.all(lines("intro\n* A\ntext\n* B"), "org")
  eq(
    { 0, 1, 1, 2 },
    vim.tbl_map(function(line)
      return outline.index_at(list, line)
    end, { 1, 2, 3, 4 })
  )
end

T["hidden lines are those pandoc leaves out with a heading"] = function()
  local function hidden(text)
    return vim.tbl_keys(outline.hidden(lines(text), "org"))
  end
  local function sorted(text)
    local list = hidden(text)
    table.sort(list)
    return list
  end
  eq(sorted("a\n* A\nb\n**** C\nc"), {})
  eq(sorted("* COMMENT A\na\n** B\nb\n* C\nc"), { 1, 2, 3, 4 })
  eq(sorted("* A :noexport:\na\n* B\nb"), { 1, 2 })
  -- An archived subtree shows like any other, unless the file says otherwise.
  eq(sorted("* A :ARCHIVE:\na\n** B\n* C"), {})
  eq(sorted("#+OPTIONS: arch:headline\n* A :ARCHIVE:\na\n** B\n* C"), { 3, 4 })
end

-- What the page numbers its sections by has to be what pandoc writes.
T["shown headings are those pandoc writes"] = function()
  if vim.fn.executable("pandoc") == 0 then
    MiniTest.skip("pandoc not installed")
  end
  local examples = {
    { "org", "intro\n* A\n** B :tag:\n* C" },
    { "org", "* A\n* B :noexport:\n** B1\n* COMMENT C\n** C1\n* D" },
    { "org", "#+EXCLUDE_TAGS: skip\n* A :noexport:\n* B :skip:\n* C" },
    { "org", "* A\n#+begin_src org\n* fake\n#+end_src\n#+begin_example\n* fake\n#+end_example\n* B" },
    { "org", "* A\n#+begin_src org\n* B" },
    { "org", "* A\n** B\n*** C\n**** D\n***** E\n* F" },
    { "org", "#+OPTIONS: H:5\n* A\n** B\n*** C\n**** D\n***** E\n* F" },
    { "org", "#+OPTIONS: toc:nil\n*** C\n**** D\n* F" },
    { "org", "* A\n**** B :ARCHIVE:\n***** C\n* COMMENT :ARCHIVE:\n* E" },
    { "org", "* A\n** B :ARCHIVE:\n*** C\n* COMMENT :ARCHIVE:\n** E\n* F" },
    { "org", "#+OPTIONS: arch:headline\n* A\n**** B :ARCHIVE:\n***** C\n* COMMENT :ARCHIVE:\n* E" },
    { "org", "* A\n  #+OPTIONS: H:4 toc:nil H:2\n** B\n*** C\n* D" },
    { "org", "#+OPTIONS: H:2\n* A\n** B\n*** C\n* D" },
    { "org", "#+TODO: NEXT | FIN\n* NEXT COMMENT a\n* NEXT b" },
    { "org", "* A\n#+begin_src markdown\n# Snippet\n#+end_src\n* B" },
    { "markdown", "# A\n\ntext\n\nB\n===\n\nC\n---\n\n### D ###" },
    { "markdown", "# A\n\n```npm install```\n\n# B" },
    { "markdown", "# A\n\n```sh\n```sh\n# no\n```\n\n# B" },
    { "markdown", "# A\n\n    ```\n\n# B" },
    { "markdown", "- item\n\n  ```sh\n  # no\n  ```\n\n# B" },
    { "markdown", "- ```sh\n  # no\n  ```\n\n# B" },
    { "markdown", "- ```sh\n  # no\n\n# B" },
    { "markdown", "> ```sh\n> # no\n> ```\n\n# B" },
    { "markdown", "> ```sh\n> # no\n\n# B" },
    { "markdown", "1. ```sh\n   # no\n   ```\n2. two\n\n# B" },
    { "markdown", "- # A\n- two\n\n> ## B\n> text\n\n# C" },
    { "markdown", "---\ntitle: Notes\n---\n\n# A" },
    { "markdown", "---\ntitle: Notes\n---\n# A\n\ntext\n---" },
    { "markdown", "- item\n  goes on\n---\n\n# A" },
    { "markdown", "- item\n\n  more\n---\n\n# A" },
    { "markdown", "- item\n\nmore\n---\n\n# A" },
    { "markdown", "> quote\ngoes on\n---\n\n# A" },
    { "markdown", "<!--\n# no\n\n# no\n-->\n\n# A" },
    { "markdown", "<!-- one line -->\n# A" },
    { "markdown", "# A\n\n```sh\n# comment\n```\n\n~~~\n# also\n~~~\n\n# B" },
  }
  for _, e in ipairs(examples) do
    local filetype, text = e[1], e[2]
    local html
    backends.run(backends.get("pandoc", { filetype = filetype }), lines(text), function(out, err)
      html = out or error(err)
    end)
    vim.wait(5000, function()
      return html ~= nil
    end)
    local written = {}
    for title in html:gsub('<nav id="TOC".-</nav>', ""):gmatch("<h%d[^>]- id=[^>]*>(.-)</h%d>") do
      written[#written + 1] = title:match("(%w+)%s*$") or title:match("(%w+)")
    end
    local found = {}
    for _, h in ipairs(outline.shown(lines(text), filetype)) do
      found[#found + 1] = h.title:match("(%w+)$")
    end
    eq({ text, found }, { text, written })
  end
end

return T
