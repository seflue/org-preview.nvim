-- Position sync between buffer and page, the pure half. Pandoc's org reader
-- has no sourcepos, so a place in the document is an anchor: the index of
-- the exported heading it lies under (0 = before the first one) and how far
-- into that section it is (line offset / section length, which the page
-- reads as pixel offset / section height). Nothing here touches a buffer or
-- a window.
local M = {}

local max_words = 6

-- What a word is: a run of ASCII letters and digits and of anything beyond
-- ASCII outside these blocks, which hold punctuation, symbols and emoji.
-- The page splits its text by the same rule (assets/client/words.js);
-- tests/fixtures/words.json checks both.
local symbols = {
  { 0x80, 0xBF },
  { 0xD7, 0xD7 },
  { 0xF7, 0xF7 },
  { 0x2000, 0x2BFF },
  { 0x2E00, 0x2E7F },
  { 0x3000, 0x303F },
  { 0xE000, 0xF8FF },
  { 0xFE00, 0xFE6F },
  { 0xFF00, 0xFF0F },
  { 0xFF1A, 0xFF20 },
  { 0x1F000, 0x1FAFF },
}

local function code_point(char)
  local first, rest = char:byte(1), { char:byte(2, -1) }
  -- The lead byte holds the bits its 2, 3 or 4 byte marker leaves.
  local cp = first % 2 ^ (6 - #rest)
  for _, byte in ipairs(rest) do
    cp = cp * 64 + byte % 64
  end
  return cp
end

--- s with every symbol replaced by what replace(char, code_point) returns.
local function replace_symbols(s, replace)
  return (
    s:gsub("[\194-\244][\128-\191]+", function(char)
      local cp = code_point(char)
      for _, block in ipairs(symbols) do
        if cp >= block[1] and cp <= block[2] then
          return replace(char, cp)
        end
      end
    end)
  )
end

--- s with a space for every byte of a symbol, so byte offsets stay and
--- [%w\128-\255]+ matches exactly the words.
local function blank_symbols(s)
  return replace_symbols(s, function(char)
    return (" "):rep(#char)
  end)
end

--- s with every symbol set apart, so it counts as a word of its own. Quotes,
--- dashes, dots and special spaces are blanked: the page draws them from
--- plain ASCII, so the buffer rarely holds them.
local function split_symbols(s)
  return replace_symbols(s, function(char, cp)
    local typographic = cp == 0xA0 or (cp >= 0x2000 and cp <= 0x206F)
    return typographic and " " or " " .. char .. " "
  end)
end

-- Name of the org block a line opens or closes: "src" for #+begin_src, ":"
-- for a dynamic block's #+begin: line.
local function org_block_name(line, word)
  local name = line:match("^%s*#%+" .. word .. "_(%S+)")
  if name then
    return name:lower()
  end
  if line:match("^%s*#%+" .. word .. ":") then
    return ":"
  end
end

--- Blocks (#+begin_x ... #+end_x, or a fence in Markdown) hold no headings
--- and no directives. Calls `visit(i, line)` for every line outside them.
--- Pandoc reads an org block only when its #+end_x follows; an open one,
--- as while typing, is plain text.
local function each_outside_blocks(lines, filetype, visit)
  local block -- org: lowercased block name; markdown: fence char and length
  local unclosed = {} -- org: names with no #+end_ after the last #+begin_ seen
  for i, line in ipairs(lines) do
    if filetype == "markdown" then
      local fence = line:match("^%s*(```+)") or line:match("^%s*(~~~+)")
      if block then
        if fence and fence:sub(1, 1) == block.char and #fence >= block.len then
          block = nil
        end
      elseif fence then
        block = { char = fence:sub(1, 1), len = #fence }
      else
        visit(i, line)
      end
    else
      if block then
        if org_block_name(line, "[eE][nN][dD]") == block then
          block = nil
        end
      else
        local name = org_block_name(line, "[bB][eE][gG][iI][nN]")
        if name and not unclosed[name] then
          local closed = false
          for j = i + 1, #lines do
            if org_block_name(lines[j], "[eE][nN][dD]") == name then
              closed = true
              break
            end
          end
          if closed then
            block = name
          else
            unclosed[name] = true
          end
        end
        if not block then
          visit(i, line)
        end
      end
    end
  end
end

local function words(s)
  return s:gmatch("%S+")
end

--- The org headings pandoc exports, as line numbers.
---
--- Pandoc exports documents, the previewer shows notes: pandoc drops whole
--- subtrees whose heading is COMMENT or carries an exclude tag, and the
--- preview inherits that, because the page only contains what pandoc kept.
--- A later "show comments" toggle would hook in here. Verified against
--- pandoc 3.10:
---   * the exclude tags are noexport, unless #+EXCLUDE_TAGS: says otherwise;
---     that replaces the default and may sit anywhere in the file
---   * COMMENT counts after an optional TODO keyword, not after a priority
---   * :ARCHIVE: does not hide anything; there is no SELECT_TAGS support
---   * only levels 1 to 6 are headings, and no deeper than #+OPTIONS: H:n;
---     deeper ones still end a subtree and can start a dropped one
local function org_headings(lines)
  local exclude = { noexport = true }
  local todo = { TODO = true, DONE = true }
  local depth = 6
  local found, exclude_set = {}, false
  each_outside_blocks(lines, "org", function(i, line)
    local stars, rest = line:match("^(%*+)%s+(.*)$")
    if stars then
      found[#found + 1] = { line = i, level = #stars, rest = rest }
      return
    end
    local key, value = line:match("^#%+([%w_]+):%s*(.*)$")
    key = key and key:lower()
    if key == "exclude_tags" then
      if not exclude_set then
        exclude, exclude_set = {}, true
      end
      for tag in words(value) do
        exclude[tag] = true
      end
    elseif key == "options" then
      local n = tonumber((" " .. value):match("%sH:(%d+)"))
      if n then
        depth = math.min(n, 6)
      end
    elseif key == "todo" or key == "seq_todo" or key == "typ_todo" then
      for word in words(value) do
        word = word:gsub("%(.*%)$", "")
        if word ~= "" and word ~= "|" then
          todo[word] = true
        end
      end
    end
  end)

  local headings, skip_level = {}, nil
  for _, h in ipairs(found) do
    if skip_level and h.level <= skip_level then
      skip_level = nil
    end
    if not skip_level then
      local title = h.rest
      local keyword, after = title:match("^(%S+)%s+(.*)$")
      if keyword and todo[keyword] then
        title = after
      elseif todo[title] then
        title = ""
      end
      local dropped = title == "COMMENT" or title:find("^COMMENT%s") ~= nil
      local tags = h.rest:match("(:[%w_@#%%:]+:)%s*$")
      for tag in (tags or ""):gmatch("[^:]+") do
        dropped = dropped or exclude[tag] == true
      end
      if dropped then
        skip_level = h.level
      elseif h.level <= depth then
        headings[#headings + 1] = h.line
      end
    end
  end
  return headings
end

-- Markdown headings, ATX and setext, in the paragraphs and fences of the top
-- level. Headings inside blockquotes and lists, and a "#" inside an HTML
-- comment, are not told apart from the text around them: the page counts the
-- first and not the second, so such a document drifts by one section each.
local function markdown_headings(lines)
  local headings = {}
  local paragraph, previous -- first line of the open paragraph, last line seen
  each_outside_blocks(lines, "markdown", function(i, line)
    if previous ~= i - 1 then
      paragraph = nil
    end
    previous = i
    local hashes, rest = line:match("^ ? ? ?(#+)(.*)$")
    if hashes and #hashes <= 6 and (rest == "" or rest:find("^%s")) then
      headings[#headings + 1] = i
      paragraph = nil
    elseif line:find("^%s*$") then
      paragraph = nil
    elseif paragraph and (line:find("^ ? ? ?=+%s*$") or line:find("^ ? ? ?%-+%s*$")) then
      headings[#headings + 1] = paragraph
      paragraph = nil
    elseif line:find("^ ? ? ?[-*_][-*_ \t]*$") and #line:gsub("[^-*_]", "") >= 3 then
      paragraph = nil -- thematic break
    elseif
      not paragraph and not (line:find("^ ? ? ?>") or line:find("^ ? ? ?[-*+]%s") or line:find("^ ? ? ?%d+[.)]%s"))
    then
      paragraph = i
    end
  end)
  return headings
end

--- Heading lines whose sections the page shows, in order.
---@param lines string[]
---@param filetype string "org" or "markdown"
---@return integer[] lines
function M.exported_headings(lines, filetype)
  if filetype == "markdown" then
    return markdown_headings(lines)
  end
  return org_headings(lines)
end

--- First and last line of section `index` (0 = before the first heading).
local function section(headings, index, total_lines)
  index = math.max(0, math.min(index, #headings))
  local first = index == 0 and 1 or headings[index]
  local last = (headings[index + 1] or total_lines + 1) - 1
  return first, math.max(first, last), index
end

--- Anchor of a line: its middle, as the page and the window place a line
--- by the middle of its row.
---@param headings integer[] from exported_headings
---@param line integer
---@param total_lines integer
---@return { index: integer, fraction: number }
function M.line_to_anchor(headings, line, total_lines)
  local index = 0
  for i, h in ipairs(headings) do
    if h > line then
      break
    end
    index = i
  end
  local first, last = section(headings, index, total_lines)
  return { index = index, fraction = (line - first + 0.5) / (last - first + 1) }
end

--- Line of an anchor; a stray anchor lands inside the document.
---@param headings integer[]
---@param anchor { index: integer, fraction: number }
---@param total_lines integer
---@return integer line
function M.anchor_to_line(headings, anchor, total_lines)
  local first, last = section(headings, anchor.index, total_lines)
  local fraction = math.max(0, math.min(anchor.fraction, 1))
  -- The epsilon keeps k/n from falling to line k-1 through float error.
  return math.min(last, first + math.floor(fraction * (last - first + 1) + 1e-9))
end

--- Pattern for the first words of `text`, in order, with anything but
--- letters and digits between them. That lets markup, whitespace, line
--- wraps and the target half of a link sit between the words the page shows.
--- `text` comes from blank_symbols or split_symbols, which decide whether
--- its symbols count.
local function words_pattern(text)
  local tokens = {}
  for line in vim.gsplit(text, "\n", { plain = true }) do
    for token in line:gmatch("[%w\128-\255]+") do
      tokens[#tokens + 1] = token
      if #tokens == max_words then
        break
      end
    end
    -- A multi-line selection is searched by its first line with words.
    if #tokens > 0 then
      break
    end
  end
  if #tokens == 0 then
    return nil
  end
  local separator = [==[(\[\[[^\]]*\]\[|[^[:alnum:]])*]==]
  for i, token in ipairs(tokens) do
    tokens[i] = token:gsub("[%p%s]", "\\%0")
  end
  -- The first word starts a word, so "cat" is not found in "concatenate".
  local boundary = tokens[1]:find("^%w") and "<" or ""
  return [[\v\c]] .. boundary .. table.concat(tokens, separator)
end

--- Byte offset of the match nearest `target`.
local function nearest(haystack, pattern, target)
  local regex = vim.regex(pattern)
  local best, best_distance
  local pos = 0
  while pos <= #haystack do
    local s, e = regex:match_str(haystack:sub(pos + 1))
    if not s then
      break
    end
    local start = pos + s
    local distance = math.abs(start - target)
    if not best_distance or distance < best_distance then
      best, best_distance = start, distance
    end
    pos = pos + math.max(e, s + 1)
  end
  return best
end

--- Where the text the page selected sits in its section: the match nearest
--- the anchor's own line.
---@param lines string[]
---@param headings integer[]
---@param anchor { index: integer, fraction: number }
---@param text string
---@return integer|nil line 1-based
---@return integer|nil col 0-based byte column
function M.find_in_section(lines, headings, anchor, text)
  local exact, by_words = words_pattern(split_symbols(text)), words_pattern(blank_symbols(text))
  if not exact then
    return nil
  end
  local first, last = section(headings, anchor.index, #lines)
  -- Lines joined by a space keep byte offsets and let a match cross a wrap.
  local starts, parts, offset = {}, {}, 0
  for i = first, last do
    starts[#starts + 1] = offset
    parts[#parts + 1] = lines[i]
    offset = offset + #lines[i] + 1
  end
  local haystack = table.concat(parts, " ")
  local target = starts[M.anchor_to_line(headings, anchor, #lines) - first + 1]
  -- With its symbols first: words alone make "µs" a mere "s".
  local best = nearest(haystack, exact, target)
  if not best and by_words then
    -- Vim takes some symbols, such as µ, for letters: a word after one would
    -- not start there.
    best = nearest(blank_symbols(haystack), by_words, target)
  end
  if not best then
    return nil
  end
  local n = 1
  while starts[n + 1] and starts[n + 1] <= best do
    n = n + 1
  end
  return first + n - 1, best - starts[n]
end

local cursor_max_words = 8
local image_ext = { png = true, jpg = true, jpeg = true, gif = true, svg = true, webp = true, avif = true }

--- The words the page shows for one org line, from byte `col` (0-based) on:
--- links show their description (an image link shows none), list bullets,
--- numbers and checkboxes are drawn, not written.
local function shown_words(line, col)
  line = blank_symbols(line)
  -- A cursor on a link's hidden target stands at the link.
  for s, e in line:gmatch("()%[%[.-%]%]()") do
    if col >= s - 1 and col < e - 1 then
      col = s - 1
    end
  end
  -- A cursor inside a word stands at its start.
  while col > 0 and line:sub(col, col):find("[%w\128-\255]") do
    col = col - 1
  end
  local function clean(s)
    s = s:gsub("%[%[([^%]]*)%]%[([^%]]*)%]%]", "%2")
    s = s:gsub("%[%[([^%]]*)%]%]", function(target)
      return image_ext[(target:match("%.(%w+)$") or ""):lower()] and "" or target
    end)
    s = s:gsub("%[fn:[^%]]*%]", "")
    s = s:gsub("^%s*[-+]%s+", ""):gsub("^%s+%*%s+", ""):gsub("^%s*%d+[.)]%s+", "")
    return (s:gsub("^%[[ xX-]%]%s+", ""))
  end
  local skip = 0
  for _ in clean(line:sub(1, col)):gmatch("[%w\128-\255]+") do
    skip = skip + 1
  end
  local words = {}
  for word in clean(line):gmatch("[%w\128-\255]+") do
    if skip > 0 then
      skip = skip - 1
    else
      words[#words + 1] = word
      if #words == cursor_max_words then
        break
      end
    end
  end
  return words
end

--- Lines of a section the page shows as text: not the heading, not a
--- #+keyword or comment line, not a property drawer or a comment block.
local function shown_lines(lines, first, last)
  local shown = {}
  local block, drawer
  for i = first, last do
    local line = lines[i]
    if block then
      if org_block_name(line, "[eE][nN][dD]") == block then
        block = nil
      elseif block ~= "comment" then
        shown[i] = true
      end
    elseif drawer then
      if line:match("^%s*:[eE][nN][dD]:%s*$") then
        drawer = nil
      elseif drawer ~= "properties" then
        shown[i] = true
      end
    else
      local name = org_block_name(line, "[bB][eE][gG][iI][nN]")
      local drawer_name = line:match("^%s*:([%w_-]+):%s*$")
      if name then
        block = name
      elseif drawer_name then
        drawer = drawer_name:lower()
      elseif not (line:match("^%s*#%+") or line:match("^%s*#%s") or line:match("^%s*#$") or line:match("^%*+%s")) then
        shown[i] = true
      end
    end
  end
  return shown
end

--- What the page needs to find the cursor's line among its rendered text:
--- `{ heading = true }` on an exported heading, else the words the line
--- shows from the cursor on, `near = 0`. A line that shows none (blank, a
--- drawer, a #+ line, an image) lends the words of the next shown line in
--- its section (`near = 1`), or of the previous one at the section's end
--- (`near = -1`). nil when the section shows no words at all.
---@param lines string[]
---@param headings integer[]
---@param line integer 1-based
---@param col integer 0-based byte column
---@return { words: string[], near: integer }|{ heading: true }|nil
function M.cursor_words(lines, headings, line, col)
  local index = M.line_to_anchor(headings, line, #lines).index
  if headings[index] == line then
    return { heading = true }
  end
  local first, last = section(headings, index, #lines)
  local shown = shown_lines(lines, first, last)
  if shown[line] then
    local words = shown_words(lines[line], col)
    if #words > 0 then
      return { words = words, near = 0 }
    end
  end
  for _, step in ipairs({ 1, -1 }) do
    local i = line + step
    while i >= first and i <= last do
      if shown[i] then
        local words = shown_words(lines[i], 0)
        if #words > 0 then
          return { words = words, near = step }
        end
      end
      i = i + step
    end
  end
end

--- The nearest line above `line` in its section that shows words on the
--- page; the section's first line (its heading) when there is none.
---@param lines string[]
---@param headings integer[]
---@param line integer 1-based
---@return integer
function M.text_line_before(lines, headings, line)
  local index = M.line_to_anchor(headings, line, #lines).index
  local first, last = section(headings, index, #lines)
  local shown = shown_lines(lines, first, last)
  for i = line - 1, first, -1 do
    if shown[i] and #shown_words(lines[i], 0) > 0 then
      return i
    end
  end
  return first
end

return M
