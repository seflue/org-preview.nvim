-- Position sync between buffer and page, the pure half. Pandoc's org reader
-- has no sourcepos, so a place in the document is an anchor: the index of
-- the exported heading it lies under (0 = before the first one) and how far
-- into that section it is (line offset / section length, which the page
-- reads as pixel offset / section height). Nothing here touches a buffer or
-- a window.
local M = {}

local max_words = 6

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

--- Pattern for the first words of `text`: every run of letters and digits
--- in order, with anything but letters and digits between them. That lets
--- markup, whitespace, line wraps and the target half of a link sit between
--- the words the page shows. The page's smart quotes and dashes (U+2010 to
--- U+2027) count as separators, not as letters.
local function words_pattern(text)
  text = text:gsub("\226\128[\144-\167]", " ")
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

--- Where the text the page selected sits in its section: the match nearest
--- the anchor's own line.
---@param lines string[]
---@param headings integer[]
---@param anchor { index: integer, fraction: number }
---@param text string
---@return integer|nil line 1-based
---@return integer|nil col 0-based byte column
function M.find_in_section(lines, headings, anchor, text)
  local pattern = words_pattern(text)
  if not pattern then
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
  local regex = vim.regex(pattern)
  local target = starts[M.anchor_to_line(headings, anchor, #lines) - first + 1]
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
  if not best then
    return nil
  end
  local n = 1
  while starts[n + 1] and starts[n + 1] <= best do
    n = n + 1
  end
  return first + n - 1, best - starts[n]
end

return M
