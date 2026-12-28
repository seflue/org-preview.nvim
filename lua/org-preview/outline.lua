-- The headings of a document, read from its lines. Links look for a heading
-- in the file, sync needs those the page shows: both ask here, so they agree
-- on what a heading is. Nothing here touches a buffer.
local M = {}

---@class OrgPreviewHeading
---@field line integer
---@field title string without markers, priority cookie and tags
---@field shown boolean whether the page shows it as a heading
---@field left_out boolean|nil the page shows neither it nor what is below it
---@field closed boolean|nil the page shows it, but nothing below it

-- Name of the org block a line opens or closes: "src" for #+begin_src, ":"
-- for a dynamic block's #+begin: line.
function M.org_block_name(line, word)
  local name = line:match("^%s*#%+" .. word .. "_(%S+)")
  if name then
    return name:lower()
  end
  if line:match("^%s*#%+" .. word .. ":") then
    return ":"
  end
end

--- Blocks (#+begin_x ... #+end_x) hold no headings and no directives. Calls
--- `visit(i, line)` for every org line outside them. Pandoc reads a block
--- only when its #+end_x follows; an open one, as while typing, is plain text.
function M.each_outside_blocks(lines, visit)
  local block -- lowercased block name
  local unclosed = {} -- names with no #+end_ after the last #+begin_ seen
  for i, line in ipairs(lines) do
    if block then
      if M.org_block_name(line, "[eE][nN][dD]") == block then
        block = nil
      end
    else
      local name = M.org_block_name(line, "[bB][eE][gG][iI][nN]")
      if name and not unclosed[name] then
        local closed = false
        for j = i + 1, #lines do
          if M.org_block_name(lines[j], "[eE][nN][dD]") == name then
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

local function words(s)
  return s:gmatch("%S+")
end

--- The title of an org heading's text: without priority cookie and tags, but
--- with a TODO keyword, which only the Org config could tell apart.
local function org_title(rest)
  return vim.trim((rest:gsub("%s+:[%w_@#%%:]+:%s*$", ""):gsub("%[#%w%]%s*", "")))
end

--- The org headings, with those pandoc exports marked as shown.
---
--- Pandoc exports documents, the previewer shows notes: pandoc drops whole
--- subtrees whose heading is COMMENT or carries an exclude tag, and the
--- preview inherits that, because the page only contains what pandoc kept.
--- A later "show comments" toggle would hook in here. Verified against
--- pandoc 3.11:
---   * the exclude tags are noexport, unless #+EXCLUDE_TAGS: says otherwise;
---     that replaces the default and may sit anywhere in the file
---   * COMMENT counts after an optional TODO keyword, not after a priority
---   * an :ARCHIVE: subtree shows, since backends.lua sets arch:t. With
---     #+OPTIONS: arch:headline in the file only its heading does, at any
---     level, and with arch:nil not even that. The tag counts
---     before COMMENT
---   * there is no SELECT_TAGS support
---   * levels 1 to 3 are headings, or 1 to n (at most 6) with #+OPTIONS: H:n;
---     deeper ones still end a subtree and can start a dropped one
local function org_headings(lines)
  local exclude = { noexport = true }
  local todo = { TODO = true, DONE = true }
  local depth = 3
  local archived = "t"
  local found, exclude_set = {}, false
  M.each_outside_blocks(lines, function(i, line)
    local stars, rest = line:match("^(%*+)%s+(.*)$")
    if stars then
      found[#found + 1] = { line = i, level = #stars, rest = rest, title = org_title(rest), shown = false }
      return
    end
    local key, value = line:match("^%s*#%+([%w_]+):%s*(.*)$")
    key = key and key:lower()
    if key == "exclude_tags" then
      if not exclude_set then
        exclude, exclude_set = {}, true
      end
      for tag in words(value) do
        exclude[tag] = true
      end
    elseif key == "options" then
      -- The last of several counts, hence the greedy match.
      local n = tonumber((" " .. value):match(".*%sH:(%d+)"))
      if n then
        depth = math.min(n, 6)
      end
      archived = (" " .. value):match(".*%sarch:(%S+)") or archived
    elseif key == "todo" or key == "seq_todo" or key == "typ_todo" then
      for word in words(value) do
        word = word:gsub("%(.*%)$", "")
        if word ~= "" and word ~= "|" then
          todo[word] = true
        end
      end
    end
  end)

  local skip_level
  for _, h in ipairs(found) do
    if skip_level and h.level <= skip_level then
      skip_level = nil
    end
    if skip_level then
      h.left_out = true
    else
      local title = h.rest
      local keyword, after = title:match("^(%S+)%s+(.*)$")
      if keyword and todo[keyword] then
        title = after
      elseif todo[title] then
        title = ""
      end
      local comment = title == "COMMENT" or title:find("^COMMENT%s") ~= nil
      local excluded, archive = false, false
      local tags = h.rest:match("(:[%w_@#%%:]+:)%s*$")
      for tag in (tags or ""):gmatch("[^:]+") do
        excluded = excluded or exclude[tag] == true
        archive = archive or tag == "ARCHIVE"
      end
      if excluded or (archive and archived == "nil") or (comment and not archive) then
        skip_level = h.level
        h.left_out = true
      elseif archive then
        h.shown = h.level <= 6
        h.closed = archived == "headline"
        skip_level = h.closed and h.level or nil
      elseif h.level <= depth then
        h.shown = true
      end
    end
  end
  return found
end

-- What a line holds behind the quote and list markers it starts with, how
-- wide those are, and whether the first is a quote.
local function behind_markers(line, in_list)
  local rest, quoted = line, line:find("^ ? ? ?>") ~= nil
  local indent = in_list and "^ *" or "^ ? ? ?"
  while true do
    local marker = rest:match("^ ? ? ?> ?") or rest:match(indent .. "[-*+] +") or rest:match(indent .. "%d+[.)] +")
    if not marker then
      return rest, #line - #rest, quoted
    end
    rest = rest:sub(#marker + 1)
  end
end

-- Line after the YAML front matter, 1 without one. Pandoc takes only
-- "key: value" lines for it, so a rule and an underline stay what they are.
local function after_front_matter(lines)
  if (lines[1] or ""):find("^%-%-%-%s*$") and (lines[2] or ""):find("^[%w_-]+%s*:") then
    for i = 2, #lines do
      if lines[i]:find("^%-%-%-%s*$") or lines[i]:find("^%.%.%.%s*$") then
        return i + 1
      end
    end
  end
  return 1
end

-- Markdown headings, ATX and setext, as pandoc finds them. This follows the
-- block rules of CommonMark as far as they decide whether a "#" or an
-- underline is a heading: fences, comments, quotes, lists and front matter.
-- Not covered: an underlined heading inside a quote or list, headings in
-- nested lists and other raw HTML blocks.
local function markdown_headings(lines)
  local headings = {}
  local function add(line, title)
    headings[#headings + 1] = { line = line, title = title, shown = true }
  end
  local fence -- open fence: { char, len, width of the markers before it, quoted }
  local comment = false
  local paragraph -- first line of the open top-level paragraph
  local contained = false -- the open paragraph belongs to a quote or list item
  local list -- where the text of the open list item starts, in columns
  local blank = true

  local function in_fence(line, indent)
    if fence.quoted then
      if not line:find("^ ? ? ?>") then
        return false
      end
      line = line:gsub("^ ? ? ?> ?", "")
    elseif line:find("%S") and indent < fence.width then
      return false
    end
    local close = line:match("^ *([`~]+)%s*$")
    if close and close:sub(1, 1) == fence.char and #close >= fence.len and indent <= fence.width + 3 then
      fence = nil
    end
    return true
  end

  local function open_line(i, line, indent)
    if list and blank and indent < list then
      list = nil
    end
    local rest, width, quoted = behind_markers(line, list)
    local rule = line:find("^ ? ? ?[-*_][-*_ ]*$") and #line:gsub("[^-*_]", "") >= 3
    if paragraph and (line:find("^ ? ? ?=+ *$") or line:find("^ ? ? ?%-+ *$")) then
      add(paragraph, vim.trim(table.concat(vim.tbl_map(vim.trim, vim.list_slice(lines, paragraph, i - 1)), " ")))
      paragraph = nil
      return
    elseif rule then
      paragraph, contained = nil, false
      list = list and indent >= list and list or nil
      return
    elseif width > 0 then
      paragraph, contained = nil, true
      if not quoted then
        list = list and indent >= list and list or width
      end
    elseif list and indent >= list then
      rest = line:sub(list + 1)
      width = list
    end
    local hashes, title = rest:match("^ ? ? ?(#+)(.*)$")
    local open = rest:match("^ ? ? ?(```+)[^`]*$") or rest:match("^ ? ? ?(~~~+)")
    hashes = hashes and #hashes <= 6 and (title == "" or title:find("^ "))
    if width == 0 and (hashes or open) then
      list = nil
    end
    if hashes then
      -- A closing run of # counts only after a space: "# C#" is "C#".
      add(i, vim.trim((vim.trim(title):gsub("^#+$", ""):gsub("%s+#+$", ""))))
      paragraph, contained = nil, false
    elseif open then
      fence = { char = open:sub(1, 1), len = #open, width = width, quoted = quoted }
      paragraph, contained = nil, false
    elseif rest:find("^ ? ? ?<!%-%-") then
      comment = not rest:find("-->", 1, true)
      paragraph = nil
    elseif not contained and width == 0 and indent <= 3 then
      paragraph = paragraph or i
    end
  end

  for i = after_front_matter(lines), #lines do
    local line = lines[i]:gsub("\r$", ""):gsub("\t", "    ")
    local indent = #line:match("^ *")
    if comment then
      comment = not line:find("-->", 1, true)
    elseif not (fence and in_fence(line, indent)) then
      fence = nil
      if line:find("%S") then
        open_line(i, line, indent)
        blank = false
      else
        paragraph, contained, blank = nil, false, true
      end
    end
  end
  return headings
end

--- Every heading of the file, in order.
---@param lines string[]
---@param filetype string "org" or "markdown"
---@return OrgPreviewHeading[]
function M.all(lines, filetype)
  if filetype == "markdown" then
    return markdown_headings(lines)
  end
  return org_headings(lines)
end

--- The headings whose sections the page shows, in order. The page numbers
--- its sections by this list.
---@param lines string[]
---@param filetype string "org" or "markdown"
---@return OrgPreviewHeading[]
function M.shown(lines, filetype)
  return vim.tbl_filter(function(h)
    return h.shown
  end, M.all(lines, filetype))
end

--- The lines the page leaves out because of a heading, as a set.
---@param lines string[]
---@param filetype string "org" or "markdown"
---@return table<integer, true>
function M.hidden(lines, filetype)
  local hidden = {}
  local all = M.all(lines, filetype)
  for i, h in ipairs(all) do
    if h.left_out or h.closed then
      for line = h.left_out and h.line or h.line + 1, all[i + 1] and all[i + 1].line - 1 or #lines do
        hidden[line] = true
      end
    end
  end
  return hidden
end

--- Index in list of the heading `line` lies under, 0 before the first one.
---@param list OrgPreviewHeading[]
---@param line integer
---@return integer
function M.index_at(list, line)
  local index = 0
  for i, h in ipairs(list) do
    if h.line > line then
      break
    end
    index = i
  end
  return index
end

return M
