local eq = MiniTest.expect.equality
local sync = require("org-preview.sync")

local T = MiniTest.new_set()

local function lines(text)
  return vim.split(text, "\n", { plain = true })
end

local function org_headings(text)
  return sync.exported_headings(lines(text), "org")
end

T["exported_headings"] = MiniTest.new_set()

T["exported_headings"]["lists every org heading"] = function()
  eq(org_headings("intro\n* A\ntext\n** B\n*** C\n* D"), { 2, 4, 5, 6 })
  eq(org_headings("just text"), {})
end

T["exported_headings"]["skips a COMMENT subtree with its children"] = function()
  eq(org_headings("* A\n* COMMENT B\n** B1\n*** B2\n* C"), { 1, 5 })
  eq(org_headings("* A\n** COMMENT B\ntext\n** C\n* D"), { 1, 4, 5 })
end

T["exported_headings"]["reads COMMENT as pandoc does"] = function()
  -- Verified with pandoc 3.10: a TODO keyword may precede COMMENT, a priority may not.
  eq(org_headings("* TODO COMMENT a\n* DONE COMMENT b\n* COMMENT\n* x"), { 4 })
  eq(org_headings("* [#A] COMMENT a\n* COMMENTED\n* comment lower\n* COMMENT:x"), { 1, 2, 3, 4 })
  eq(org_headings("* NEXT COMMENT a"), { 1 })
end

T["exported_headings"]["knows custom TODO keywords"] = function()
  eq(org_headings("#+TODO: NEXT(n) | FIN(f)\n* NEXT COMMENT a\n* FIN COMMENT b\n* c"), { 4 })
end

T["exported_headings"]["skips noexport subtrees"] = function()
  eq(org_headings("* A\n* B :noexport:\n** B1\n* C :x:noexport:y:\n* D"), { 1, 5 })
  eq(org_headings("* A :noexport:  \n* B\t:noexport:\n* C"), { 3 })
end

T["exported_headings"]["keeps ARCHIVE and other tags"] = function()
  eq(org_headings("* A :ARCHIVE:\n** B\n* C :work:"), { 1, 2, 3 })
end

T["exported_headings"]["matches tags case-sensitively and only at the end"] = function()
  eq(org_headings("* A :NoExport:\n* B :noexport:x\n* C :noexport: x"), { 1, 2, 3 })
end

T["exported_headings"]["lets EXCLUDE_TAGS replace the default"] = function()
  eq(org_headings("#+EXCLUDE_TAGS: skip\n* A :noexport:\n* B :skip:\n* C"), { 2, 4 })
  eq(org_headings("#+exclude_tags: x y\n* A :x:\n* B :y:\n* C :noexport:"), { 4 })
end

T["exported_headings"]["reads EXCLUDE_TAGS from anywhere in the file"] = function()
  eq(org_headings("* A :noexport:\n#+EXCLUDE_TAGS: skip\n* B :skip:"), { 1 })
end

T["exported_headings"]["accumulates several EXCLUDE_TAGS lines"] = function()
  eq(org_headings("#+EXCLUDE_TAGS: a\n#+EXCLUDE_TAGS: b\n* A :a:\n* B :b:\n* C"), { 5 })
end

T["exported_headings"]["lets an empty EXCLUDE_TAGS exclude nothing"] = function()
  eq(org_headings("#+EXCLUDE_TAGS:\n* A :noexport:\n* B"), { 2, 3 })
end

T["exported_headings"]["ignores stars inside blocks"] = function()
  eq(org_headings("* A\n#+begin_src org\n* fake\n#+end_src\n* B"), { 1, 5 })
  eq(org_headings("* A\n#+BEGIN_EXAMPLE\n* fake\n#+END_EXAMPLE\n#+begin_quote\n* q\n#+end_quote\n* B"), { 1, 8 })
  -- An end line of another block type does not close the block.
  eq(org_headings("* A\n#+begin_src\n* f\n#+end_example\n* g\n#+end_src\n* B"), { 1, 7 })
end

T["exported_headings"]["ignores a block that is never closed"] = function()
  -- Pandoc reads an open #+begin_x without its #+end_x as text, as in the middle of typing.
  eq(org_headings("* A\n#+begin_src\n* B\n#+end_example\n* C"), { 1, 3, 5 })
  eq(org_headings("* A\n#+begin_quote\n* B"), { 1, 3 })
end

T["exported_headings"]["ignores stars inside dynamic blocks"] = function()
  eq(org_headings("* A\n#+begin: clocktable\n* fake\n#+end:\n* B"), { 1, 5 })
  eq(org_headings("* A\n#+begin: x\n* B"), { 1, 3 })
end

T["exported_headings"]["leaves out headings deeper than six stars"] = function()
  eq(org_headings("* A\n****** F\n******* G\n* B"), { 1, 2, 4 })
  -- They still end and drop subtrees.
  eq(org_headings("****** A :noexport:\n******* B\n****** C"), { 3 })
  eq(org_headings("* A :noexport:\n******* B\n* C"), { 3 })
end

T["exported_headings"]["stops at the OPTIONS H level"] = function()
  eq(org_headings("#+OPTIONS: H:2\n* A\n** B\n*** C\n* D"), { 2, 3, 5 })
  eq(org_headings("#+OPTIONS: toc:nil H:1 num:t\n* A\n** B"), { 2 })
  eq(org_headings("#+OPTIONS: H:9\n****** A\n******* B"), { 2 })
  eq(org_headings("* A\n** B\n#+OPTIONS: H:1"), { 1 })
end

T["exported_headings"]["ignores directives inside blocks"] = function()
  eq(org_headings("#+begin_src org\n#+EXCLUDE_TAGS: skip\n#+end_src\n* A :noexport:\n* B"), { 5 })
end

T["exported_headings"]["ignores indented stars and stars without a space"] = function()
  eq(org_headings("* A\n  * item\n*B\n* B"), { 1, 4 })
end

T["exported_headings"]["lists markdown ATX headings"] = function()
  eq(
    sync.exported_headings(lines("intro\n# A\ntext\n## B\n###### C\n####### no\n#tag\n# D #"), "markdown"),
    { 2, 4, 5, 8 }
  )
end

T["exported_headings"]["lists indented and setext markdown headings"] = function()
  eq(sync.exported_headings(lines("   # A\n    # code\n# B"), "markdown"), { 1, 3 })
  eq(sync.exported_headings(lines("Title\n=====\ntext\n\nSub\n---\ntext"), "markdown"), { 1, 5 })
  eq(sync.exported_headings(lines("Two\nline title\n---"), "markdown"), { 1 })
  eq(sync.exported_headings(lines("Sub\n -  \nx"), "markdown"), { 1 })
end

T["exported_headings"]["does not read a rule or a list item as setext"] = function()
  eq(sync.exported_headings(lines("text\n\n---\nmore\n\n- item\n---"), "markdown"), {})
  eq(sync.exported_headings(lines("> quote\n---\n```\ncode\n```\n---"), "markdown"), {})
  eq(sync.exported_headings(lines("# A\n---"), "markdown"), { 1 })
end

T["exported_headings"]["skips markdown fenced code"] = function()
  local md = "# A\n```sh\n# comment\n```\n~~~\n# also\n~~~\n# B\n````\n```\n# in\n````\n# C"
  eq(sync.exported_headings(lines(md), "markdown"), { 1, 8, 13 })
end

T["exported_headings"]["does not apply the org drop rule to markdown"] = function()
  eq(sync.exported_headings(lines("# A :noexport:\n# COMMENT b"), "markdown"), { 1, 2 })
end

T["anchors"] = MiniTest.new_set()

-- 10 lines; sections: 0 = 1..2, 1 = 3..5, 2 = 6..10.
local headings = { 3, 6 }

T["anchors"]["place a line before the first heading in section 0"] = function()
  eq(sync.line_to_anchor(headings, 1, 10), { index = 0, fraction = 0.25 })
  eq(sync.line_to_anchor(headings, 2, 10), { index = 0, fraction = 0.75 })
  eq(sync.line_to_anchor({}, 4, 8), { index = 0, fraction = 0.4375 })
end

T["anchors"]["place a heading line at the middle of its section's first line"] = function()
  eq(sync.line_to_anchor(headings, 3, 10), { index = 1, fraction = 0.5 / 3 })
  eq(sync.line_to_anchor(headings, 6, 10), { index = 2, fraction = 0.1 })
end

T["anchors"]["measure the fraction to the middle of the line over section length"] = function()
  eq(sync.line_to_anchor(headings, 4, 10), { index = 1, fraction = 1.5 / 3 })
  eq(sync.line_to_anchor(headings, 5, 10), { index = 1, fraction = 2.5 / 3 })
end

T["anchors"]["end the last section at the last line"] = function()
  eq(sync.line_to_anchor(headings, 10, 10), { index = 2, fraction = 0.9 })
  eq(sync.anchor_to_line(headings, { index = 2, fraction = 0.8 }, 10), 10)
end

T["anchors"]["map an anchor back to a line"] = function()
  eq(sync.anchor_to_line(headings, { index = 0, fraction = 0 }, 10), 1)
  eq(sync.anchor_to_line(headings, { index = 1, fraction = 0 }, 10), 3)
  eq(sync.anchor_to_line(headings, { index = 1, fraction = 0.5 }, 10), 4)
  eq(sync.anchor_to_line({}, { index = 0, fraction = 0.5 }, 8), 5)
end

T["anchors"]["round-trip every line"] = function()
  for _, hs in ipairs({ {}, { 1 }, { 3, 6 }, { 2, 3, 10 } }) do
    for line = 1, 10 do
      eq({ hs, line, sync.anchor_to_line(hs, sync.line_to_anchor(hs, line, 10), 10) }, { hs, line, line })
    end
  end
end

T["anchors"]["clamp stray anchors into the document"] = function()
  eq(sync.anchor_to_line(headings, { index = 9, fraction = 0.5 }, 10), 8)
  eq(sync.anchor_to_line(headings, { index = 1, fraction = 7 }, 10), 5)
  eq(sync.anchor_to_line(headings, { index = 1, fraction = -1 }, 10), 3)
end

T["find_in_section"] = MiniTest.new_set()

local doc = lines(table.concat({
  "#+TITLE: Doc", -- 1
  "Preamble words here.", -- 2
  "* First", -- 3
  "Some *bold* and =code= text,", -- 4
  "see [[https://example.org/x][the docs]] now.", -- 5
  "A hard-wrapped sentence that", -- 6
  "continues on the next line.", -- 7
  "* Second", -- 8
  "Repeat me. Other text.", -- 9
  "Filler.", -- 10
  "Filler.", -- 11
  "Filler.", -- 12
  "Repeat me again.", -- 13
}, "\n"))
local doc_headings = { 3, 8 }

local function find(index, fraction, text)
  return sync.find_in_section(doc, doc_headings, { index = index, fraction = fraction }, text)
end

T["find_in_section"]["finds plain text with its column"] = function()
  local line, col = find(1, 0, "bold")
  eq({ line, col }, { 4, 6 })
end

T["find_in_section"]["finds text across inline markup"] = function()
  local line, col = find(1, 0, "Some bold and code text")
  eq({ line, col }, { 4, 0 })
end

T["find_in_section"]["finds text across a link target"] = function()
  local line, col = find(1, 0, "see the docs now")
  eq({ line, col }, { 5, 0 })
end

T["find_in_section"]["finds text across a hard line wrap"] = function()
  local line, col = find(1, 0, "sentence that continues on")
  eq({ line, col }, { 6, 15 })
end

T["find_in_section"]["ignores case and typographic punctuation"] = function()
  local line, col = find(1, 0, "HARD\226\128\147WRAPPED")
  eq({ line, col }, { 6, 2 })
end

T["find_in_section"]["finds text across a symbol"] = function()
  local text = lines("* A\nfoo x\nfoo → bar baz")
  local line, col = sync.find_in_section(text, { 1 }, { index = 1, fraction = 0 }, "foo bar baz")
  eq({ line, col }, { 3, 0 })
  line, col = sync.find_in_section(text, { 1 }, { index = 1, fraction = 0 }, "foo → bar baz")
  eq({ line, col }, { 3, 0 })
end

T["find_in_section"]["searches the heading line too"] = function()
  local line, col = find(2, 0, "Second")
  eq({ line, col }, { 8, 2 })
end

T["find_in_section"]["searches section 0 before the first heading"] = function()
  local line, col = find(0, 0, "words here")
  eq({ line, col }, { 2, 9 })
end

T["find_in_section"]["searches only the anchored section"] = function()
  eq(find(2, 0, "Preamble words"), nil)
  eq(find(1, 0, "Repeat me"), nil)
end

T["find_in_section"]["uses the first line of a multi-line selection"] = function()
  local line, col = find(1, 0, "Some bold\nsomething that is not in the source")
  eq({ line, col }, { 4, 0 })
end

T["find_in_section"]["uses only the first few words"] = function()
  local line, col = find(1, 0, "Some bold and code text see the docs now not really in there")
  eq({ line, col }, { 4, 0 })
end

T["find_in_section"]["takes the occurrence nearest the anchor"] = function()
  local first = { find(2, 0, "Repeat me") }
  local last = { find(2, 1, "Repeat me") }
  eq({ first[1], first[2] }, { 9, 0 })
  eq({ last[1], last[2] }, { 13, 0 })
end

T["find_in_section"]["matches whole words only"] = function()
  local text = lines("* A\nconcatenate the cat")
  local line, col = sync.find_in_section(text, { 1 }, { index = 1, fraction = 0 }, "cat")
  eq({ line, col }, { 2, 16 })
end

T["find_in_section"]["returns nil on a miss"] = function()
  eq(find(1, 0, "no such text"), nil)
  eq(find(1, 0, "bold text"), nil)
end

T["find_in_section"]["returns nil without words to search"] = function()
  eq(find(1, 0, ""), nil)
  eq(find(1, 0, "  \n "), nil)
  eq(find(1, 0, "*** ..."), nil)
end

T["cursor_words"] = MiniTest.new_set()

local note = lines(table.concat({
  "#+TITLE: Note", -- 1
  "* First :tag:", -- 2
  ":PROPERTIES:", -- 3
  ":ID: 1111", -- 4
  ":END:", -- 5
  "", -- 6
  "Some *bold* and =code= text, see [[https://example.org/x][the docs]] now.", -- 7
  "- [ ] a checkbox item", -- 8
  "  1. a numbered item", -- 9
  "Isn't it — over?", -- 10
  "#+begin_src lua", -- 11
  "local x = 1", -- 12
  "#+end_src", -- 13
  "[[file:image.png]]", -- 14
  "* Second", -- 15
  "Last words.", -- 16
  "", -- 17
}, "\n"))
local note_headings = { 2, 15 }

local function words(line, col)
  return sync.cursor_words(note, note_headings, line, col or 0)
end

T["cursor_words"]["splits words as the page does"] = function()
  -- The same examples check the page (tests/client/words.test.mjs).
  local examples = vim.json.decode(table.concat(vim.fn.readfile("tests/fixtures/words.json"), "\n"))
  for _, e in ipairs(examples) do
    local found = sync.cursor_words({ e.text }, {}, 1, 0)
    eq({ e.char or e.text, found and found.words or {} }, { e.char or e.text, e.words })
  end
end

T["cursor_words"]["starts at the word under a cursor behind a symbol"] = function()
  eq(sync.cursor_words({ "foo → bar baz" }, {}, 1, #"foo → b"), { words = { "bar", "baz" }, near = 0 })
  eq(sync.cursor_words({ "foo →bar baz" }, {}, 1, #"foo →b"), { words = { "bar", "baz" }, near = 0 })
end

T["cursor_words"]["gives the words the page shows, without markup or link targets"] = function()
  eq(words(7), { words = { "Some", "bold", "and", "code", "text", "see", "the", "docs" }, near = 0 })
end

T["cursor_words"]["starts at the word under the cursor"] = function()
  eq(words(7, 35).words, { "the", "docs", "now" })
  eq(words(7, 16).words, { "code", "text", "see", "the", "docs", "now" })
end

T["cursor_words"]["leaves out list bullets, numbers and checkboxes"] = function()
  eq(words(8).words, { "a", "checkbox", "item" })
  eq(words(9).words, { "a", "numbered", "item" })
end

T["cursor_words"]["splits at apostrophes and dashes as the page's smart quotes do"] = function()
  eq(words(10).words, { "Isn", "t", "it", "over" })
end

T["cursor_words"]["keeps the code of a src block"] = function()
  eq(words(12).words, { "local", "x", "1" })
end

T["cursor_words"]["marks a heading line"] = function()
  eq(words(2), { heading = true })
end

T["cursor_words"]["takes the next text line for a line the page does not show"] = function()
  for _, line in ipairs({ 3, 4, 5, 6, 11 }) do
    eq({ line, words(line).near }, { line, 1 })
  end
  eq(words(4).words[1], "Some")
  eq(words(11).words, { "local", "x", "1" })
end

T["cursor_words"]["takes the previous text line at the end of a section"] = function()
  eq(words(13), { words = { "local", "x", "1" }, near = -1 })
  eq(words(14), { words = { "local", "x", "1" }, near = -1 })
  eq(words(17), { words = { "Last", "words" }, near = -1 })
end

T["cursor_words"]["text_line_before finds the previous line that shows words"] = function()
  eq(sync.text_line_before(note, note_headings, 12), 10)
  eq(sync.text_line_before(note, note_headings, 7), 2)
  eq(sync.text_line_before(note, note_headings, 16), 15)
end

T["cursor_words"]["gives nothing when the section shows no text"] = function()
  eq(sync.cursor_words(lines("* A\n:PROPERTIES:\n:END:\n* B"), { 1, 4 }, 2, 0), nil)
end

T["find_in_section"]["starts a word after a symbol"] = function()
  local text = { "one", "Es dauert 10 µs lang", "a×b lang", "end" }
  local anchor = { index = 0, fraction = 0 }
  eq({ sync.find_in_section(text, {}, anchor, "µs lang") }, { 2, 13 })
  eq({ sync.find_in_section(text, {}, anchor, "×b lang") }, { 3, 1 })
end

T["find_in_section"]["finds a selection that is only a symbol"] = function()
  local text = { "one", "done ✅ here", "costs 5 € now", "end" }
  local anchor = { index = 0, fraction = 0 }
  eq({ sync.find_in_section(text, {}, anchor, "✅") }, { 2, 5 })
  eq({ sync.find_in_section(text, {}, anchor, " €\n") }, { 3, 8 })
  eq(sync.find_in_section(text, {}, anchor, "-"), nil)
end

T["find_in_section"]["takes a selected symbol literally before its words"] = function()
  local text = { "one symbol", "Es dauert 10 µs lang", "end" }
  eq({ sync.find_in_section(text, {}, { index = 0, fraction = 0 }, "µs") }, { 2, 13 })
  -- Markup in the buffer: the words find it.
  text[2] = "Es dauert *10* µs lang"
  eq({ sync.find_in_section(text, {}, { index = 0, fraction = 0 }, "10 µs lang") }, { 2, 11 })
end

T["find_in_section"]["finds symbols across markup, not in a far copy"] = function()
  local text = {
    "Use =File= → =Save as= for it.",
    "- it takes 20",
    "  µs here",
    "[[https://example.org][Foo]] → bar",
    ("filler "):rep(20),
    "Copies: File → Save as, 20 µs, Foo → bar.",
  }
  local function at(line, selected)
    return sync.find_in_section(text, {}, { index = 0, fraction = (line - 0.5) / #text }, selected)
  end
  eq(at(1, "File → Save as"), 1)
  eq(at(2, "20 µs"), 2)
  eq(at(4, "Foo → bar"), 4)
  eq(at(6, "Foo → bar"), 6)
end

T["find_in_section"]["finds symbols and typographic punctuation together"] = function()
  local text = { "one", [["it's over" -- done → next...]], "end" }
  eq(sync.find_in_section(text, {}, { index = 0, fraction = 0 }, "“it’s over” – done → next…"), 2)
end

return T
